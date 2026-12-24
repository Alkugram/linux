// Group calls (video chats) behind the C API of alkucalls.h, set up as the Mac client sets them up
// (tgcalls/macos/Sources/OngoingCallThreadLocalContext.mm, GroupCallThreadLocalContext).
#include "engine.h"

#include "group/GroupInstanceCustomImpl.h"
#include "group/GroupInstanceImpl.h"
#include "group/GroupInstanceReferenceImpl.h"
#include "platform/PlatformInterface.h"

#include <atomic>
#include <map>

namespace {

// The sound card, whose microphone opens only while the user is unmuted. WebRTC starts recording whenever something
// could be sent, so what it asks for is only remembered while muted. Also hides the module's microphone mute, which on
// PulseAudio is the switch of the whole system: muting in a call would mute the microphone for every program.
class GuardedAudio : public tgcalls::DefaultWrappedAudioDeviceModule {
public:
	explicit GuardedAudio(webrtc::scoped_refptr<webrtc::AudioDeviceModule> impl) : DefaultWrappedAudioDeviceModule(std::move(impl)) {}

	int32_t MicrophoneMuteIsAvailable(bool *available) override { *available = false; return 0; }
	int32_t SetMicrophoneMute(bool) override { return -1; }

	int32_t InitRecording() override {
		_initialized = true;
		return _open ? DefaultWrappedAudioDeviceModule::InitRecording() : 0;
	}
	bool RecordingIsInitialized() const override { return _initialized; }
	int32_t StartRecording() override {
		_wanted = true;
		if (!_open) return 0;
		const auto result = DefaultWrappedAudioDeviceModule::StartRecording();
		update();
		return result;
	}
	int32_t StopRecording() override {
		_wanted = _initialized = false;
		const auto result = DefaultWrappedAudioDeviceModule::StopRecording();
		update();
		return result;
	}
	bool Recording() const override { return _wanted; }

	// On the worker thread, as everything here.
	void setOpen(bool open) {
		if (_open == open) return;
		_open = open;
		if (open) {
			if (_initialized || _wanted) DefaultWrappedAudioDeviceModule::InitRecording();
			if (_wanted) DefaultWrappedAudioDeviceModule::StartRecording();
		} else {
			DefaultWrappedAudioDeviceModule::StopRecording();
		}
		update();
	}
	bool microphone() const { return _microphone; }

private:
	void update() { _microphone = DefaultWrappedAudioDeviceModule::Recording(); }

	bool _open = false, _initialized = false, _wanted = false;
	std::atomic<bool> _microphone{ false };
};

// The Mac's requestMediaChannelDescriptions task: the answer comes later, or never once cancelled.
class Unknown final : public tgcalls::RequestMediaChannelDescriptionTask {
public:
	using Done = std::function<void(std::vector<tgcalls::MediaChannelDescription> &&)>;
	explicit Unknown(Done done) : _done(std::move(done)) {}
	void cancel() override {
		std::lock_guard<std::mutex> lock(_mutex);
		_done = nullptr;
	}
	void finish(std::vector<tgcalls::MediaChannelDescription> &&descriptions) {
		Done done;
		{
			std::lock_guard<std::mutex> lock(_mutex);
			std::swap(done, _done);
		}
		if (done) done(std::move(descriptions));
	}
private:
	std::mutex _mutex;
	Done _done;
};

struct Unknowns {
	std::mutex mutex;
	int next = 1;
	std::map<int, std::shared_ptr<Unknown>> tasks;
};

tgcalls::VideoChannelDescription::Quality Quality(int value) {
	using Value = tgcalls::VideoChannelDescription::Quality;
	return value >= ALKUCALLS_QUALITY_FULL ? Value::Full : value == ALKUCALLS_QUALITY_MEDIUM ? Value::Medium : Value::Thumbnail;
}

} // namespace

struct alkucalls_group {
	alkucalls_group_config config;
	std::shared_ptr<Gate> gate = std::make_shared<Gate>();
	std::shared_ptr<Unknowns> unknowns = std::make_shared<Unknowns>();
	std::shared_ptr<webrtc::scoped_refptr<GuardedAudio>> audio = std::make_shared<webrtc::scoped_refptr<GuardedAudio>>();
	std::shared_ptr<ToneMeter> meter;
	std::shared_ptr<tgcalls::Threads> threads;
	std::unique_ptr<tgcalls::GroupInstanceInterface> instance;
};

struct alkucalls_group_output {
	std::shared_ptr<Gate> gate = std::make_shared<Gate>();
	std::shared_ptr<FrameSink> sink;
};

EXPORT int alkucalls_group_abi(void) { return ALKUCALLS_GROUP_ABI; }

static alkucalls_group *Create(const alkucalls_group_config *config, alkucalls_group_crypt crypt) {
	auto result = std::make_unique<alkucalls_group>();
	result->config = *config;
	result->config.log_path = result->config.input_device = result->config.output_device = nullptr;
	const auto c = result->config;
	const auto gate = result->gate;
	result->threads = tgcalls::StaticThreads::getThreads();

	auto descriptor = tgcalls::GroupInstanceDescriptor();
	descriptor.threads = result->threads;
	const auto log = String(config->log_path);
	descriptor.config.need_log = !log.empty();
	descriptor.config.logPath.data = log;
	descriptor.networkStateUpdated = [gate, c](tgcalls::GroupNetworkState state) {
		if (c.network) gate->pass([&] { c.network(c.context, state.isConnected); });
	};
	descriptor.audioLevelsUpdated = [gate, c](const tgcalls::GroupLevelsUpdate &update) {
		if (!c.levels) return;
		auto levels = std::vector<alkucalls_group_level>();
		for (const auto &it : update.updates) levels.push_back({ it.ssrc, it.value.isMuted ? 0.f : it.value.level, !it.value.isMuted && it.value.voice });
		gate->pass([&] { c.levels(c.context, levels.data(), int(levels.size())); });
	};
	descriptor.initialInputDeviceId = String(config->input_device);
	descriptor.initialOutputDeviceId = String(config->output_device);
	descriptor.initialEnableNoiseSuppression = config->noise_suppression != 0;
	descriptor.videoContentType = tgcalls::VideoContentType::Generic;
	descriptor.videoCodecPreferences = { tgcalls::VideoCodecName::H264, tgcalls::VideoCodecName::VP8 };
	descriptor.minOutgoingVideoBitrateKbit = 500;
	descriptor.requestMediaChannelDescriptions = [gate, c, unknowns = result->unknowns](const std::vector<uint32_t> &sources, Unknown::Done done) {
		const auto task = std::make_shared<Unknown>(std::move(done));
		auto request = 0;
		{
			std::lock_guard<std::mutex> lock(unknowns->mutex);
			request = unknowns->next++;
			unknowns->tasks[request] = task;
		}
		if (c.unknown) gate->pass([&] { c.unknown(c.context, request, sources.data(), int(sources.size())); });
		return std::static_pointer_cast<tgcalls::RequestMediaChannelDescriptionTask>(task);
	};
	auto create = std::function<webrtc::scoped_refptr<webrtc::AudioDeviceModule>(webrtc::TaskQueueFactory *)>();
	if (config->test_tone > 0) {
		result->meter = std::make_shared<ToneMeter>();
		auto options = tgcalls::FakeAudioDeviceModule::Options();
		options.samples_per_sec = kRate;
		options.num_channels = 1;
		options.reports_builtin_processing = true;
		create = tgcalls::FakeAudioDeviceModule::Creator(result->meter, std::make_shared<ToneRecorder>(config->test_tone), options);
	} else {
		create = [](webrtc::TaskQueueFactory *factory) { return SystemAudio(factory); };
	}
	descriptor.createAudioDeviceModule = [create, audio = result->audio](webrtc::TaskQueueFactory *factory) -> webrtc::scoped_refptr<webrtc::AudioDeviceModule> {
		const auto module = create(factory);
		if (!module) return nullptr;
		*audio = webrtc::make_ref_counted<GuardedAudio>(module);
		return *audio;
	};
	if (crypt) {
		descriptor.isConference = true;
		descriptor.e2eEncryptDecrypt = [gate, c, crypt](const std::vector<uint8_t> &data, int64_t user, bool encrypt, int32_t prefix) {
			auto result = std::vector<uint8_t>(data.size() + 4096);
			auto size = 0;
			gate->pass([&] { size = crypt(c.context, encrypt, user, prefix, data.data(), int(data.size()), result.data(), int(result.size())); });
			result.resize(std::max(size, 0));
			return result;
		};
	}
	if (config->custom) result->instance = std::make_unique<tgcalls::GroupInstanceCustomImpl>(std::move(descriptor));
	else result->instance = std::make_unique<tgcalls::GroupInstanceReferenceImpl>(std::move(descriptor));
	return result.release();
}

EXPORT alkucalls_group *alkucalls_group_create(const alkucalls_group_config *config) { return Create(config, nullptr); }
EXPORT alkucalls_group *alkucalls_group_create_encrypted(const alkucalls_group_config *config, alkucalls_group_crypt crypt) {
	return crypt ? Create(config, crypt) : nullptr;
}

EXPORT void alkucalls_group_emit_payload(alkucalls_group *group) {
	group->instance->emitJoinPayload([gate = group->gate, c = group->config](const tgcalls::GroupJoinPayload &payload) {
		if (c.payload) gate->pass([&] { c.payload(c.context, payload.audioSsrc, payload.json.c_str()); });
	});
}
EXPORT void alkucalls_group_join(alkucalls_group *group, const char *response) {
	group->instance->setConnectionMode(tgcalls::GroupConnectionMode::GroupConnectionModeRtc);
	group->instance->setJoinResponsePayload(String(response));
}
EXPORT void alkucalls_group_describe(alkucalls_group *group, int request, const uint32_t *sources, const int64_t *users, int count) {
	std::shared_ptr<Unknown> task;
	{
		std::lock_guard<std::mutex> lock(group->unknowns->mutex);
		const auto it = group->unknowns->tasks.find(request);
		if (it == group->unknowns->tasks.end()) return;
		task = it->second;
		group->unknowns->tasks.erase(it);
	}
	auto descriptions = std::vector<tgcalls::MediaChannelDescription>();
	for (int i = 0; i < count; ++i) {
		auto value = tgcalls::MediaChannelDescription();
		value.audioSsrc = sources[i];
		value.userId = users[i];
		descriptions.push_back(value);
	}
	task->finish(std::move(descriptions));
}

EXPORT void alkucalls_group_set_muted(alkucalls_group *group, int muted) {
	const auto guard = [audio = group->audio, muted] { if (*audio) (*audio)->setOpen(!muted); };
	// The engine's own start runs on the media thread, so this goes there too: it can't overtake the module's creation.
	const auto post = [threads = group->threads, guard] {
		threads->getMediaThread()->PostTask([threads, guard] { threads->getWorkerThread()->BlockingCall([&] { guard(); }); });
	};
	if (muted) post();
	group->instance->setIsMuted(muted != 0);
	if (!muted) post();
}
EXPORT void alkucalls_group_set_noise_suppression(alkucalls_group *group, int on) { group->instance->setIsNoiseSuppressionEnabled(on != 0); }
EXPORT void alkucalls_group_set_camera(alkucalls_group *group, alkucalls_camera *camera) {
	group->instance->setVideoCapture(camera ? camera->capture : nullptr);
}
EXPORT void alkucalls_group_set_audio_devices(alkucalls_group *group, const char *input, const char *output) {
	if (input) group->instance->setAudioInputDevice(input);
	if (output) group->instance->setAudioOutputDevice(output);
}
EXPORT void alkucalls_group_set_volume(alkucalls_group *group, uint32_t source, double volume) { group->instance->setVolume(source, volume); }
EXPORT void alkucalls_group_request_videos(alkucalls_group *group, const alkucalls_group_video *videos, int count) {
	auto list = std::vector<tgcalls::VideoChannelDescription>();
	for (int i = 0; i < count; ++i) {
		const auto &video = videos[i];
		auto value = tgcalls::VideoChannelDescription();
		value.audioSsrc = video.audio_source;
		value.userId = video.user;
		value.endpointId = String(video.endpoint);
		value.minQuality = Quality(video.min_quality);
		value.maxQuality = Quality(video.max_quality);
		for (int j = 0; j < video.group_count; ++j) {
			const auto &sources = video.groups[j];
			value.ssrcGroups.push_back({ String(sources.semantics), std::vector<uint32_t>(sources.sources, sources.sources + sources.count) });
		}
		list.push_back(std::move(value));
	}
	group->instance->setRequestedVideoChannels(std::move(list));
}
EXPORT alkucalls_group_output *alkucalls_group_output_open(alkucalls_group *group, const char *endpoint, void *context, alkucalls_frame frame) {
	auto result = std::make_unique<alkucalls_group_output>();
	result->sink = std::make_shared<FrameSink>(result->gate, context, frame);
	group->instance->addIncomingVideoOutput(String(endpoint), result->sink);
	return result.release();
}
EXPORT void alkucalls_group_output_close(alkucalls_group_output *output) {
	output->gate->close();
	delete output;
}

EXPORT void alkucalls_group_stop(alkucalls_group *group) {
	group->gate->close();
	std::thread([group = std::unique_ptr<alkucalls_group>(group)]() mutable {
		auto stopped = std::make_shared<std::promise<void>>();
		group->instance->stop([stopped] { stopped->set_value(); });
		stopped->get_future().wait_for(std::chrono::seconds(5));
		group->instance.reset();
		// The sound card belongs to the worker thread.
		group->threads->getWorkerThread()->BlockingCall([&] { *group->audio = nullptr; });
		group.reset();
	}).detach();
}

EXPORT int alkucalls_group_test_microphone(alkucalls_group *group) {
	int open = 0;
	group->threads->getWorkerThread()->BlockingCall([&] { open = *group->audio && (*group->audio)->microphone(); });
	return open;
}
EXPORT double alkucalls_group_test_level(alkucalls_group *group, double hertz) { return group->meter ? group->meter->level(hertz) : 0; }
