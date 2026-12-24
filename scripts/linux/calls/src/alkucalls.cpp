// libalkucalls.so: tgcalls behind the C API of alkucalls.h, set up as the Mac client sets it up
// (tgcalls/macos/Sources/OngoingCallThreadLocalContext.mm).
#include "engine.h"

#include "Instance.h"
#include "v2/InstanceV2CompatImpl.h"
#include "v2/InstanceV2Impl.h"
#include "v2/InstanceV2ReferenceImpl.h"

#include "modules/video_capture/video_capture_factory.h"
#include "modules/video_capture/video_capture_options.h"

#include <algorithm>

namespace {

const std::vector<std::string> &Versions() {
	static const auto versions = [] {
		tgcalls::Register<tgcalls::InstanceV2Impl>();
		tgcalls::Register<tgcalls::InstanceV2ReferenceImpl>();
		tgcalls::Register<tgcalls::InstanceV2CompatImpl>();
		auto result = tgcalls::Meta::Versions();
		std::sort(result.begin(), result.end(), [](const std::string &a, const std::string &b) { return atoi(a.c_str()) < atoi(b.c_str()); });
		return result;
	}();
	return versions;
}

} // namespace

struct alkucalls_call {
	std::shared_ptr<Gate> gate = std::make_shared<Gate>();
	std::unique_ptr<tgcalls::Instance> instance;
	std::shared_ptr<FrameSink> sink;
	std::shared_ptr<ToneMeter> meter;
};

EXPORT int alkucalls_abi(void) { return ALKUCALLS_ABI; }
EXPORT int alkucalls_max_layer(void) { Versions(); return tgcalls::Meta::MaxLayer(); }
EXPORT int alkucalls_version_count(void) { return int(Versions().size()); }
EXPORT const char *alkucalls_version(int index) {
	return index >= 0 && index < int(Versions().size()) ? Versions()[index].c_str() : nullptr;
}

EXPORT void alkucalls_audio_devices(int input, void *context, alkucalls_device found) {
	auto devices = std::vector<std::string>();
	tgcalls::StaticThreads::getWorkerThread()->BlockingCall([&] {
		const auto audio = SystemAudio(nullptr);
		if (!audio || audio->Init() != 0) return;
		const int count = input ? audio->RecordingDevices() : audio->PlayoutDevices();
		for (int i = 0; i < count; ++i) {
			char name[webrtc::kAdmMaxDeviceNameSize + 1] = { 0 }, guid[webrtc::kAdmMaxGuidSize + 1] = { 0 };
			if ((input ? audio->RecordingDeviceName(i, name, guid) : audio->PlayoutDeviceName(i, name, guid)) == 0) devices.push_back(name);
			else devices.push_back(std::string());
		}
		audio->Terminate();
	});
	// PulseAudio's module gives names without ids; tgcalls takes "#<index>" for those.
	for (size_t i = 0; i < devices.size(); ++i) {
		if (!devices[i].empty()) found(context, ("#" + std::to_string(i)).c_str(), devices[i].c_str());
	}
}

EXPORT void alkucalls_cameras(void *context, alkucalls_device found) {
	auto options = webrtc::VideoCaptureOptions();
	options.set_allow_v4l2(true);
	const auto info = std::unique_ptr<webrtc::VideoCaptureModule::DeviceInfo>(webrtc::VideoCaptureFactory::CreateDeviceInfo(&options));
	if (!info) return;
	for (uint32_t i = 0; i < info->NumberOfDevices(); ++i) {
		char name[256] = { 0 }, id[256] = { 0 };
		if (info->GetDeviceName(i, name, sizeof(name), id, sizeof(id)) == 0) found(context, id, name);
	}
}

EXPORT alkucalls_camera *alkucalls_camera_open(const char *device, void *context, alkucalls_frame frame, void (*failed)(void *context)) {
	auto result = std::make_unique<alkucalls_camera>();
	result->sink = std::make_shared<FrameSink>(result->gate, context, frame);
	result->capture = tgcalls::VideoCaptureInterface::Create(tgcalls::StaticThreads::getThreads(), String(device));
	if (failed) {
		result->capture->setOnFatalError([gate = result->gate, context, failed] { gate->pass([&] { failed(context); }); });
	}
	result->capture->setOutput(result->sink);
	return result.release();
}
EXPORT void alkucalls_camera_switch(alkucalls_camera *camera, const char *device) {
	camera->capture->switchToDevice(String(device), false);
}
EXPORT void alkucalls_camera_set_active(alkucalls_camera *camera, int active) {
	camera->capture->setState(active ? tgcalls::VideoState::Active : tgcalls::VideoState::Paused);
}
EXPORT void alkucalls_camera_close(alkucalls_camera *camera) {
	camera->gate->close();
	camera->capture->setOutput(nullptr);
	delete camera;
}

EXPORT alkucalls_call *alkucalls_create(const alkucalls_config *config) {
	const auto version = String(config->version);
	if (std::find(Versions().begin(), Versions().end(), version) == Versions().end()) return nullptr;
	auto result = std::make_unique<alkucalls_call>();
	const auto gate = result->gate;
	const auto c = *config;

	auto key = std::make_shared<std::array<uint8_t, tgcalls::EncryptionKey::kSize>>();
	memcpy(key->data(), config->key, key->size());
	auto descriptor = tgcalls::Descriptor{ .encryptionKey = tgcalls::EncryptionKey(key, config->outgoing != 0) };
	descriptor.version = version;
	descriptor.config.initializationTimeout = config->connect_timeout > 0 ? config->connect_timeout : 30.;
	descriptor.config.receiveTimeout = config->packet_timeout > 0 ? config->packet_timeout : 10.;
	descriptor.config.enableP2P = config->allow_p2p != 0;
	descriptor.config.enableAEC = true;
	descriptor.config.enableNS = true;
	descriptor.config.enableAGC = true;
	descriptor.config.logPath.data = String(config->log_path);
	descriptor.config.maxApiLayer = tgcalls::Meta::MaxLayer();
	descriptor.config.enableHighBitrateVideo = true;
	descriptor.config.customParameters = config->custom_parameters && *config->custom_parameters ? config->custom_parameters : "{}";
	for (int i = 0; i < config->server_count; ++i) {
		const auto &server = config->servers[i];
		auto value = tgcalls::RtcServer();
		value.id = server.id;
		value.host = String(server.host);
		value.port = server.port;
		value.login = String(server.login);
		value.password = String(server.password);
		value.isTurn = server.turn != 0;
		value.isTcp = server.tcp != 0;
		descriptor.rtcServers.push_back(value);
	}
	descriptor.initialNetworkType = tgcalls::NetworkType::WiFi;
	descriptor.mediaDevicesConfig.audioInputId = String(config->input_device);
	descriptor.mediaDevicesConfig.audioOutputId = String(config->output_device);
	descriptor.initialInputDeviceId = String(config->input_device);
	descriptor.initialOutputDeviceId = String(config->output_device);
	if (config->camera) descriptor.videoCapture = config->camera->capture;

	descriptor.stateUpdated = [gate, c](tgcalls::State state) {
		auto value = ALKUCALLS_CONNECTING;
		switch (state) {
		case tgcalls::State::Established: value = ALKUCALLS_CONNECTED; break;
		case tgcalls::State::Failed: value = ALKUCALLS_FAILED; break;
		case tgcalls::State::Reconnecting: value = ALKUCALLS_RECONNECTING; break;
		default: break;
		}
		if (c.state) gate->pass([&] { c.state(c.context, value); });
	};
	descriptor.signalBarsUpdated = [gate, c](int bars) {
		if (c.signal_bars) gate->pass([&] { c.signal_bars(c.context, bars); });
	};
	descriptor.audioLevelUpdated = [gate, c](float level) {
		if (c.audio_level) gate->pass([&] { c.audio_level(c.context, level); });
	};
	descriptor.remoteBatteryLevelIsLowUpdated = [gate, c](bool low) {
		if (c.remote_battery_low) gate->pass([&] { c.remote_battery_low(c.context, low); });
	};
	descriptor.remoteMediaStateUpdated = [gate, c](tgcalls::AudioState audio, tgcalls::VideoState video) {
		const int value = video == tgcalls::VideoState::Active ? ALKUCALLS_VIDEO_ACTIVE
			: video == tgcalls::VideoState::Paused ? ALKUCALLS_VIDEO_PAUSED : ALKUCALLS_VIDEO_INACTIVE;
		if (c.remote_media) gate->pass([&] { c.remote_media(c.context, audio == tgcalls::AudioState::Active, value); });
	};
	descriptor.signalingDataEmitted = [gate, c](const std::vector<uint8_t> &data) {
		if (c.signaling) gate->pass([&] { c.signaling(c.context, data.data(), int(data.size())); });
	};
	if (config->test_tone > 0) {
		result->meter = std::make_shared<ToneMeter>();
		auto options = tgcalls::FakeAudioDeviceModule::Options();
		options.samples_per_sec = kRate;
		options.num_channels = 1;
		options.reports_builtin_processing = true; // noise suppression would remove a steady tone
		descriptor.createAudioDeviceModule = tgcalls::FakeAudioDeviceModule::Creator(result->meter,
			std::make_shared<ToneRecorder>(config->test_tone), options);
	} else {
		descriptor.createAudioDeviceModule = [](webrtc::TaskQueueFactory *factory) { return SystemAudio(factory); };
	}
	result->instance = tgcalls::Meta::Create(version, std::move(descriptor));
	if (!result->instance) return nullptr;
	result->sink = std::make_shared<FrameSink>(gate, config->context, config->frame);
	result->instance->setIncomingVideoOutput(result->sink);
	result->instance->setNetworkType(tgcalls::NetworkType::WiFi);
	return result.release();
}

EXPORT void alkucalls_receive_signaling(alkucalls_call *call, const uint8_t *data, int length) {
	call->instance->receiveSignalingData(std::vector<uint8_t>(data, data + length));
}
EXPORT void alkucalls_set_muted(alkucalls_call *call, int muted) { call->instance->setMuteMicrophone(muted != 0); }
EXPORT void alkucalls_set_camera(alkucalls_call *call, alkucalls_camera *camera) {
	call->instance->setVideoCapture(camera ? camera->capture : nullptr);
}
EXPORT void alkucalls_set_audio_devices(alkucalls_call *call, const char *input, const char *output) {
	if (input) call->instance->setAudioInputDevice(input);
	if (output) call->instance->setAudioOutputDevice(output);
}
EXPORT void alkucalls_set_output_volume(alkucalls_call *call, float volume) { call->instance->setOutputVolume(volume); }

EXPORT void alkucalls_stop(alkucalls_call *call) {
	call->gate->close();
	// Stopping and freeing join the engine's threads; the caller is the app's main thread, so do both elsewhere.
	std::thread([call = std::unique_ptr<alkucalls_call>(call)]() mutable {
		auto stopped = std::make_shared<std::promise<void>>();
		call->instance->stop([stopped](tgcalls::FinalState) { stopped->set_value(); });
		stopped->get_future().wait_for(std::chrono::seconds(5));
		call.reset();
	}).detach();
}

EXPORT double alkucalls_test_level(alkucalls_call *call, double hertz) { return call->meter ? call->meter->level(hertz) : 0; }
