// What the one-to-one calls (alkucalls.cpp) and the group calls (alkucalls_group.cpp) of the engine share.
#pragma once
#include "alkucalls.h"

#include "FakeAudioDeviceModule.h"
#include "StaticThreads.h"
#include "VideoCaptureInterface.h"

#include "api/audio/create_audio_device_module.h"
#include "api/environment/environment_factory.h"
#include "api/video/i420_buffer.h"
#include "api/video/video_frame.h"
#include "api/video/video_sink_interface.h"
#include "libyuv.h"
#include "modules/audio_device/include/audio_device.h"
#include "rtc_base/thread.h"

#include <chrono>
#include <cmath>
#include <future>
#include <mutex>
#include <thread>

#define EXPORT extern "C" __attribute__((visibility("default")))

namespace {

using Sink = webrtc::VideoSinkInterface<webrtc::VideoFrame>;

// Lets callbacks through until closed; close() waits for one that is running.
class Gate {
public:
	template <typename Call> void pass(Call &&call) {
		std::lock_guard<std::recursive_mutex> lock(_mutex);
		if (_open) call();
	}
	void close() {
		std::lock_guard<std::recursive_mutex> lock(_mutex);
		_open = false;
	}
private:
	std::recursive_mutex _mutex;
	bool _open = true;
};

// Turns frames into upright BGRA pictures for the app.
class FrameSink final : public Sink {
public:
	FrameSink(std::shared_ptr<Gate> gate, void *context, alkucalls_frame frame) : _gate(std::move(gate)), _context(context), _frame(frame) {}
	void OnFrame(const webrtc::VideoFrame &frame) override {
		if (!_frame) return;
		auto buffer = frame.video_frame_buffer()->ToI420();
		if (!buffer) return;
		if (frame.rotation() != webrtc::kVideoRotation_0) buffer = webrtc::I420Buffer::Rotate(*buffer, frame.rotation());
		const int width = buffer->width(), height = buffer->height(), stride = width * 4;
		std::lock_guard<std::mutex> lock(_mutex);
		_pixels.resize(size_t(stride) * height);
		libyuv::I420ToARGB(buffer->DataY(), buffer->StrideY(), buffer->DataU(), buffer->StrideU(), buffer->DataV(), buffer->StrideV(),
			_pixels.data(), stride, width, height);
		_gate->pass([&] { _frame(_context, _pixels.data(), width, height, stride); });
	}
private:
	std::shared_ptr<Gate> _gate;
	void *_context;
	alkucalls_frame _frame;
	std::mutex _mutex;
	std::vector<uint8_t> _pixels;
};

constexpr int kRate = 48000, kFrame = kRate / 100;

class ToneRecorder final : public tgcalls::FakeAudioDeviceModule::Recorder {
public:
	explicit ToneRecorder(double hertz) : _hertz(hertz) {}
	tgcalls::AudioFrame Record() override {
		for (int i = 0; i < kFrame; ++i, ++_position) _samples[i] = int16_t(8000 * std::sin(2 * M_PI * _hertz * _position / kRate));
		auto frame = tgcalls::AudioFrame();
		frame.audio_samples = _samples;
		frame.num_samples = kFrame;
		frame.bytes_per_sample = 2;
		frame.num_channels = 1;
		frame.samples_per_sec = kRate;
		return frame;
	}
private:
	double _hertz;
	int64_t _position = 0;
	int16_t _samples[kFrame];
};

class ToneMeter final : public tgcalls::FakeAudioDeviceModule::Renderer {
public:
	bool Render(const tgcalls::AudioFrame &frame) override {
		std::lock_guard<std::mutex> lock(_mutex);
		if (!frame.audio_samples) return true;
		for (size_t i = 0; i < frame.num_samples; ++i) {
			_heard[_position++ % kRate] = frame.audio_samples[i * frame.num_channels];
		}
		return true;
	}
	double level(double hertz) {
		std::lock_guard<std::mutex> lock(_mutex);
		double re = 0, im = 0;
		for (int i = 0; i < kRate; ++i) {
			const double sample = _heard[(_position + i) % kRate] / 32768.0, angle = 2 * M_PI * hertz * i / kRate;
			re += sample * std::cos(angle);
			im += sample * std::sin(angle);
		}
		return 2 * std::sqrt(re * re + im * im) / kRate;
	}
private:
	std::mutex _mutex;
	int64_t _position = 0;
	int16_t _heard[kRate] = {};
};

std::string String(const char *text) { return text ? std::string(text) : std::string(); }

webrtc::scoped_refptr<webrtc::AudioDeviceModule> SystemAudio(webrtc::TaskQueueFactory *factory) {
	const auto environment = factory ? webrtc::CreateEnvironment(factory) : webrtc::CreateEnvironment();
	return webrtc::CreateAudioDeviceModule(environment, webrtc::AudioDeviceModule::kPlatformDefaultAudio);
}

} // namespace

struct alkucalls_camera {
	std::shared_ptr<Gate> gate = std::make_shared<Gate>();
	std::shared_ptr<tgcalls::VideoCaptureInterface> capture;
	std::shared_ptr<FrameSink> sink;
};
