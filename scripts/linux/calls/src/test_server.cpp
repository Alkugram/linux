#include "test_server.h"

#include "group/GroupNetworkManager.h"
#include "third-party/json11.hpp"

#include "api/environment/environment_factory.h"
#include "p2p/base/basic_async_resolver_factory.h"
#include "p2p/base/basic_packet_socket_factory.h"
#include "p2p/base/p2p_transport_channel.h"
#include "p2p/client/basic_port_allocator.h"
#include "p2p/dtls/dtls_transport.h"
#include "pc/dtls_srtp_transport.h"
#include "pc/ice_transport.h"
#include "modules/rtp_rtcp/source/rtp_packet_received.h"
#include "rtc_base/crypto_random.h"
#include "rtc_base/logging.h"
#include "rtc_base/rtc_certificate_generator.h"
#include "rtc_base/thread.h"

#include <cstring>
#include <map>
#include <set>
#include <unistd.h>

namespace {

struct Leg;

class Srtp final : public webrtc::DtlsSrtpTransport {
public:
	Srtp(const webrtc::FieldTrialsView &trials, std::function<void(const webrtc::RtpPacketReceived &)> packet)
	: DtlsSrtpTransport(true, trials), _packet(std::move(packet)) {}
	void ProcessRtpPacket(const webrtc::RtpPacketReceived &packet, bool) override { _packet(packet); }
private:
	std::function<void(const webrtc::RtpPacketReceived &)> _packet;
};

// The server's end of one participant's connection: GroupNetworkManager with the roles turned round.
struct Leg {
	uint32_t source = 0;
	std::set<uint32_t> skipped; // the higher video layers
	std::string ufrag = webrtc::CreateRandomString(webrtc::ICE_UFRAG_LENGTH), pwd = webrtc::CreateRandomString(webrtc::ICE_PWD_LENGTH);
	webrtc::scoped_refptr<webrtc::RTCCertificate> certificate;
	std::unique_ptr<webrtc::BasicPortAllocator> allocator;
	std::unique_ptr<webrtc::P2PTransportChannel> channel;
	webrtc::scoped_refptr<webrtc::IceTransportInterface> ice;
	std::unique_ptr<webrtc::DtlsTransportInternalImpl> dtls;
	std::unique_ptr<Srtp> srtp;
	std::vector<webrtc::Candidate> candidates;
	~Leg() { srtp.reset(); dtls.reset(); ice = nullptr; channel.reset(); allocator.reset(); }
};

} // namespace

struct test_server {
	webrtc::Environment env = webrtc::CreateEnvironment();
	std::unique_ptr<webrtc::Thread> thread = webrtc::Thread::CreateWithSocketServer();
	std::unique_ptr<webrtc::BasicPacketSocketFactory> sockets;
	std::unique_ptr<webrtc::BasicNetworkManager> networks;
	std::unique_ptr<webrtc::BasicAsyncDnsResolverFactory> resolver;
	std::vector<std::unique_ptr<Leg>> legs;
	std::map<uint32_t, int> packets;

	void forward(Leg *from, const webrtc::RtpPacketReceived &packet) {
		++packets[packet.Ssrc()];
		if (from->skipped.count(packet.Ssrc())) return;
		for (const auto &leg : legs) {
			if (leg.get() == from || !leg->srtp->IsWritable(false)) continue;
			auto copy = webrtc::CopyOnWriteBuffer(std::span<const uint8_t>(packet.data(), packet.size()), packet.size() + 64);
			leg->srtp->SendRtpPacket(&copy, webrtc::AsyncSocketPacketOptions(), webrtc::PF_SRTP_BYPASS);
		}
	}
	void forwardControl(Leg *from, const webrtc::CopyOnWriteBuffer &packet) {
		for (const auto &leg : legs) {
			if (leg.get() == from || !leg->srtp->IsWritable(true)) continue;
			auto copy = webrtc::CopyOnWriteBuffer(std::span<const uint8_t>(packet.data(), packet.size()), packet.size() + 64);
			leg->srtp->SendRtcpPacket(&copy, webrtc::AsyncSocketPacketOptions(), webrtc::PF_SRTP_BYPASS);
		}
	}
};

static std::vector<uint32_t> Sources(const json11::Json &payload, const char *semantics, size_t index) {
	auto result = std::vector<uint32_t>();
	for (const auto &group : payload["ssrc-groups"].array_items()) {
		if (group["semantics"].string_value() != semantics || index-- != 0) continue;
		for (const auto &source : group["sources"].array_items()) result.push_back(uint32_t(int64_t(source.number_value())));
		break;
	}
	return result;
}

extern "C" test_server *test_server_create(void) {
	if (getenv("SERVER_LOG")) webrtc::LogMessage::LogToDebug(webrtc::LS_INFO);
	auto result = new test_server();
	result->thread->Start();
	result->thread->BlockingCall([&] {
		result->sockets = std::make_unique<webrtc::BasicPacketSocketFactory>(result->thread->socketserver());
		result->networks = std::make_unique<webrtc::BasicNetworkManager>(result->env, result->thread->socketserver());
		result->resolver = std::make_unique<webrtc::BasicAsyncDnsResolverFactory>();
	});
	return result;
}

extern "C" void test_server_video(const char *text, uint32_t out[6]) {
	std::string error;
	const auto payload = json11::Json::parse(text, error);
	const auto layers = Sources(payload, "SIM", 0);
	for (size_t i = 0; i < 3; ++i) {
		const auto pair = Sources(payload, "FID", i);
		// A conference call sends one layer and names no simulcast.
		out[i] = i < layers.size() ? layers[i] : i == 0 && !pair.empty() ? pair[0] : 0;
		out[3 + i] = pair.size() > 1 ? pair[1] : 0;
	}
}

extern "C" char *test_server_join(test_server *server, uint32_t source, const char *text, const char *endpoint) {
	std::string error;
	const auto payload = json11::Json::parse(text, error);
	auto leg = std::make_unique<Leg>();
	const auto raw = leg.get();
	raw->source = source;
	for (size_t i = 0; i < 3; ++i) {
		const auto pair = Sources(payload, "FID", i);
		if (i > 0) raw->skipped.insert(pair.begin(), pair.end());
	}
	server->thread->BlockingCall([&] {
		raw->certificate = webrtc::RTCCertificateGenerator::GenerateCertificate(webrtc::KeyParams(webrtc::KT_ECDSA), std::nullopt);
		raw->allocator = std::make_unique<webrtc::BasicPortAllocator>(server->env, server->networks.get(), server->sockets.get(), nullptr, nullptr);
		raw->allocator->set_flags(raw->allocator->flags() | webrtc::PORTALLOCATOR_DISABLE_TCP);
		raw->allocator->Initialize();
		raw->allocator->SetConfiguration({}, {}, 0, webrtc::NO_PRUNE, nullptr);
		webrtc::IceTransportInit init(server->env);
		init.set_port_allocator(raw->allocator.get());
		init.set_async_dns_resolver_factory(server->resolver.get());
		raw->channel = webrtc::P2PTransportChannel::Create("server", 0, std::move(init));
		raw->channel->SetIceParameters(webrtc::IceParameters(raw->ufrag, raw->pwd, false));
		raw->channel->SetIceRole(webrtc::ICEROLE_CONTROLLING);
		raw->channel->SetRemoteIceMode(webrtc::ICEMODE_FULL);
		// The PeerConnection engine offers, so it controls too.
		raw->channel->SubscribeRoleConflict(raw, [raw](webrtc::IceTransportInternal *) {
			raw->channel->SetIceRole(raw->channel->GetIceRole() == webrtc::ICEROLE_CONTROLLING ? webrtc::ICEROLE_CONTROLLED : webrtc::ICEROLE_CONTROLLING);
		});
		raw->channel->SubscribeCandidateGathered(raw, [raw](webrtc::IceTransportInternal *, const webrtc::Candidate &candidate) { raw->candidates.push_back(candidate); });
		raw->channel->SetRemoteIceParameters(webrtc::IceParameters(payload["ufrag"].string_value(), payload["pwd"].string_value(), false));
		raw->ice = webrtc::make_ref_counted<webrtc::IceTransportWithPointer>(raw->channel.get());
		raw->dtls = std::make_unique<webrtc::DtlsTransportInternalImpl>(server->env, raw->ice, tgcalls::GroupNetworkManager::getDefaulCryptoOptions());
		raw->dtls->SetDtlsRole(webrtc::SSLRole::SSL_CLIENT);
		raw->dtls->SetLocalCertificate(raw->certificate);
		raw->srtp = std::make_unique<Srtp>(server->env.field_trials(), [server, raw](const webrtc::RtpPacketReceived &packet) { server->forward(raw, packet); });
		raw->srtp->SetDtlsTransports(raw->dtls.get(), nullptr);
		raw->srtp->SubscribeRtcpPacketReceived(raw, [server, raw](webrtc::CopyOnWriteBuffer packet, std::optional<webrtc::Timestamp>, webrtc::EcnMarking) { server->forwardControl(raw, packet); });
		const auto &print = payload["fingerprints"][0];
		const auto fingerprint = webrtc::SSLFingerprint::CreateUniqueFromRfc4572(print["hash"].string_value(), print["fingerprint"].string_value());
		if (fingerprint) raw->dtls->SetRemoteParameters(fingerprint->algorithm, fingerprint->digest.data(), fingerprint->digest.size(), std::nullopt);
		raw->channel->MaybeStartGathering();
		server->legs.push_back(std::move(leg));
	});
	usleep(700000);
	using json11::Json;
	auto answer = std::string();
	server->thread->BlockingCall([&] {
		auto candidates = Json::array();
		for (const auto &it : raw->candidates) {
			if (it.protocol() != "udp" || it.address().ipaddr().family() != AF_INET) continue;
			candidates.push_back(Json::object{ { "port", it.address().PortAsString() }, { "protocol", "udp" }, { "network", "1" }, { "generation", "0" },
				{ "id", std::string(it.id()) }, { "component", "1" }, { "foundation", std::string(it.foundation()) }, { "priority", std::to_string(it.priority()) },
				{ "ip", it.address().ipaddr().ToString() }, { "type", "host" } });
		}
		const auto print = webrtc::SSLFingerprint::CreateFromCertificate(*raw->certificate);
		const auto feedback = Json::array{ Json::object{ { "type", "goog-remb" } }, Json::object{ { "type", "transport-cc" } }, Json::object{ { "type", "ccm fir" } },
			Json::object{ { "type", "nack" } }, Json::object{ { "type", "nack pli" } } };
		answer = Json(Json::object{
			{ "transport", Json::object{ { "ufrag", raw->ufrag }, { "pwd", raw->pwd }, { "candidates", candidates },
				{ "fingerprints", Json::array{ Json::object{ { "hash", print->algorithm }, { "fingerprint", print->GetRfc4572Fingerprint() }, { "setup", "active" } } } } } },
			{ "video", Json::object{ { "endpoint", endpoint },
				{ "payload-types", Json::array{
					Json::object{ { "id", 104 }, { "name", "H264" }, { "clockrate", 90000 }, { "rtcp-fbs", feedback },
						{ "parameters", Json::object{ { "level-asymmetry-allowed", "1" }, { "packetization-mode", "1" }, { "profile-level-id", "42e01f" } } } },
					Json::object{ { "id", 105 }, { "name", "rtx" }, { "clockrate", 90000 }, { "parameters", Json::object{ { "apt", "104" } } } } } },
				{ "rtp-hdrexts", Json::array{
					Json::object{ { "id", 2 }, { "uri", "http://www.webrtc.org/experiments/rtp-hdrext/abs-send-time" } },
					Json::object{ { "id", 3 }, { "uri", "http://www.ietf.org/id/draft-holmer-rmcat-transport-wide-cc-extensions-01" } },
					Json::object{ { "id", 13 }, { "uri", "urn:3gpp:video-orientation" } } } } } },
		}).dump();
	});
	return strdup(answer.c_str());
}

extern "C" int test_server_packets(test_server *server, uint32_t source) {
	int result = 0;
	server->thread->BlockingCall([&] { result = server->packets[source]; });
	return result;
}

extern "C" void test_server_destroy(test_server *server) {
	server->thread->BlockingCall([&] { server->legs.clear(); server->resolver.reset(); server->networks.reset(); server->sockets.reset(); });
	delete server;
}
