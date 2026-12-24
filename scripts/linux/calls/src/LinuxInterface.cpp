// tgcalls' platform for Linux: WebRTC's own software codecs, tgcalls' desktop camera (V4L2) and a test picture. The
// desktop platform of tgcalls (platform/tdesktop) also brings screen capture, which this build leaves out.
#include "LinuxInterface.h"

#include "VideoCapturerInterface.h"
#include "platform/PlatformInterface.h"
#include "platform/tdesktop/VideoCameraCapturer.h"
#include "platform/tdesktop/VideoCapturerTrackSource.h"

#include "api/video/i420_buffer.h"
#include "api/video_codecs/builtin_video_decoder_factory.h"
#include "api/video_codecs/builtin_video_encoder_factory.h"
#include "media/base/media_constants.h"
#include "pc/video_track_source_proxy.h"
#include "rtc_base/time_utils.h"

#include <atomic>
#include <chrono>
#include <thread>

namespace tgcalls {
namespace {

using Sink = webrtc::VideoSinkInterface<webrtc::VideoFrame>;

VideoCapturerTrackSource *Internal(const webrtc::scoped_refptr<webrtc::VideoTrackSourceInterface> &source) {
	return static_cast<VideoCapturerTrackSource *>(static_cast<webrtc::VideoTrackSourceProxy *>(source.get())->internal());
}

// 640x480 at 15 frames a second: a grey ramp with a bright square that walks across it.
class TestPicture {
public:
	explicit TestPicture(std::shared_ptr<Sink> sink) : _sink(std::move(sink)) {}
	~TestPicture() { setActive(false); }

	void setActive(bool active) {
		if (active == _running) return;
		_running = active;
		if (active) {
			_thread = std::thread([this] { run(); });
		} else if (_thread.joinable()) {
			_thread.join();
		}
	}

private:
	void run() {
		constexpr int width = 640, height = 480, side = 120;
		for (int tick = 0; _running; ++tick) {
			auto buffer = webrtc::I420Buffer::Create(width, height);
			const int left = (tick * 8) % (width - side), top = (height - side) / 2;
			for (int y = 0; y < height; ++y) {
				auto row = buffer->MutableDataY() + y * buffer->StrideY();
				for (int x = 0; x < width; ++x) {
					const bool square = x >= left && x < left + side && y >= top && y < top + side;
					row[x] = square ? 235 : uint8_t(40 + x * 100 / width);
				}
			}
			for (int y = 0; y < buffer->ChromaHeight(); ++y) {
				memset(buffer->MutableDataU() + y * buffer->StrideU(), 150, buffer->ChromaWidth());
				memset(buffer->MutableDataV() + y * buffer->StrideV(), 110, buffer->ChromaWidth());
			}
			_sink->OnFrame(webrtc::VideoFrame::Builder().set_video_frame_buffer(buffer)
				.set_rotation(webrtc::kVideoRotation_0).set_timestamp_us(webrtc::TimeMicros()).build());
			std::this_thread::sleep_for(std::chrono::milliseconds(66));
		}
	}

	std::shared_ptr<Sink> _sink;
	std::atomic<bool> _running{false};
	std::thread _thread;
};

class LinuxCapturer final : public VideoCapturerInterface {
public:
	LinuxCapturer(webrtc::scoped_refptr<webrtc::VideoTrackSourceInterface> source, std::string deviceId,
			std::function<void(VideoState)> stateUpdated, std::pair<int, int> &outResolution)
	: _source(source), _stateUpdated(std::move(stateUpdated)) {
		const auto sink = Internal(source)->sink();
		if (deviceId == kTestCamera) {
			_test = std::make_unique<TestPicture>(sink);
			_test->setActive(true);
			outResolution = { 640, 480 };
		} else {
			_camera = std::make_unique<VideoCameraCapturer>(sink);
			_camera->setDeviceId(deviceId);
			_camera->setState(VideoState::Active);
			outResolution = _camera->resolution();
		}
	}
	~LinuxCapturer() override { setUncroppedOutput(nullptr); }

	void setState(VideoState state) override {
		if (_test) _test->setActive(state == VideoState::Active);
		if (_camera) _camera->setState(state);
		if (_stateUpdated) _stateUpdated(state);
	}
	void setPreferredCaptureAspectRatio(float ratio) override {
		if (_camera) _camera->setPreferredCaptureAspectRatio(ratio);
	}
	void setUncroppedOutput(std::shared_ptr<Sink> sink) override {
		if (_output) _source->RemoveSink(_output.get());
		_output = std::move(sink);
		if (_output) _source->AddOrUpdateSink(_output.get(), webrtc::VideoSinkWants());
	}
	int getRotation() override { return 0; }
	void setOnFatalError(std::function<void()> error) override {
		if (_camera) _camera->setOnFatalError(std::move(error));
	}

private:
	webrtc::scoped_refptr<webrtc::VideoTrackSourceInterface> _source;
	std::function<void(VideoState)> _stateUpdated;
	std::shared_ptr<Sink> _output;
	std::unique_ptr<VideoCameraCapturer> _camera;
	std::unique_ptr<TestPicture> _test;
};

class LinuxInterface final : public PlatformInterface {
public:
	std::unique_ptr<webrtc::VideoEncoderFactory> makeVideoEncoderFactory(bool, bool) override {
		return webrtc::CreateBuiltinVideoEncoderFactory();
	}
	std::unique_ptr<webrtc::VideoDecoderFactory> makeVideoDecoderFactory() override {
		return webrtc::CreateBuiltinVideoDecoderFactory();
	}
	bool supportsEncoding(const std::string &codec) override {
		return codec == webrtc::kH264CodecName || codec == webrtc::kVp8CodecName || codec == webrtc::kVp9CodecName;
	}
	webrtc::scoped_refptr<webrtc::VideoTrackSourceInterface> makeVideoSource(webrtc::Thread *signaling, webrtc::Thread *worker) override {
		auto source = webrtc::scoped_refptr<VideoCapturerTrackSource>(new webrtc::RefCountedObject<VideoCapturerTrackSource>());
		return webrtc::VideoTrackSourceProxy::Create(signaling, worker, source);
	}
	void adaptVideoSource(webrtc::scoped_refptr<webrtc::VideoTrackSourceInterface>, int, int, int) override {}
	std::unique_ptr<VideoCapturerInterface> makeVideoCapturer(webrtc::scoped_refptr<webrtc::VideoTrackSourceInterface> source,
			std::string deviceId, std::function<void(VideoState)> stateUpdated, std::function<void(PlatformCaptureInfo)>,
			std::shared_ptr<PlatformContext>, std::pair<int, int> &outResolution) override {
		return std::make_unique<LinuxCapturer>(source, deviceId, std::move(stateUpdated), outResolution);
	}
};

} // namespace

std::unique_ptr<PlatformInterface> CreatePlatformInterface() {
	return std::make_unique<LinuxInterface>();
}

} // namespace tgcalls
