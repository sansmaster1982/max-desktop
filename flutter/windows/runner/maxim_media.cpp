// record_windows streams PCM. Encode it in memory so protected voice messages
// never need a plaintext recording on disk. Called on a Dart worker isolate.
#include <windows.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mftransform.h>
#include <wmcodecdsp.h>
#include <wrl/client.h>

#include <algorithm>
#include <cstdint>

namespace {
using Microsoft::WRL::ComPtr;
constexpr DWORD kRate = 44100;
constexpr DWORD kFrameBytes = 1024 * 2;  // AAC-LC, mono PCM16

#define CHECK_MF(call)                              \
  do {                                              \
    const HRESULT hr_result = (call);               \
    if (FAILED(hr_result)) return hr_result;        \
  } while (false)

HRESULT Configure(IMFTransform* encoder, bool input) {
  ComPtr<IMFMediaType> type;
  CHECK_MF(MFCreateMediaType(&type));
  CHECK_MF(type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio));
  CHECK_MF(type->SetGUID(MF_MT_SUBTYPE, input ? MFAudioFormat_PCM
                                              : MFAudioFormat_AAC));
  CHECK_MF(type->SetUINT32(MF_MT_AUDIO_NUM_CHANNELS, 1));
  CHECK_MF(type->SetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, kRate));
  CHECK_MF(type->SetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, 16));
  if (input) return encoder->SetInputType(0, type.Get(), 0);
  CHECK_MF(type->SetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, 12000));
  CHECK_MF(type->SetUINT32(MF_MT_AAC_PAYLOAD_TYPE, 1));  // ADTS
  return encoder->SetOutputType(0, type.Get(), 0);
}

HRESULT ReadFrames(IMFTransform* encoder, DWORD buffer_size, BYTE* output,
                   DWORD capacity, DWORD& written) {
  while (true) {
    ComPtr<IMFSample> sample;
    ComPtr<IMFMediaBuffer> buffer;
    CHECK_MF(MFCreateSample(&sample));
    CHECK_MF(MFCreateMemoryBuffer(buffer_size, &buffer));
    CHECK_MF(sample->AddBuffer(buffer.Get()));
    MFT_OUTPUT_DATA_BUFFER packet{};
    packet.pSample = sample.Get();
    DWORD status = 0;
    const HRESULT result = encoder->ProcessOutput(0, 1, &packet, &status);
    if (packet.pEvents) packet.pEvents->Release();
    if (result == MF_E_TRANSFORM_NEED_MORE_INPUT) return S_OK;
    CHECK_MF(result);
    DWORD size = 0;
    CHECK_MF(buffer->GetCurrentLength(&size));
    if (!size || size > capacity - written) return E_FAIL;
    BYTE* bytes = nullptr;
    CHECK_MF(buffer->Lock(&bytes, nullptr, nullptr));
    memcpy(output + written, bytes, size);
    CHECK_MF(buffer->Unlock());
    written += size;
  }
}

HRESULT Encode(const BYTE* pcm, DWORD length, BYTE* output, DWORD capacity,
               DWORD& written) {
  ComPtr<IMFTransform> encoder;
  CHECK_MF(CoCreateInstance(CLSID_AACMFTEncoder, nullptr, CLSCTX_INPROC_SERVER,
                            IID_PPV_ARGS(&encoder)));
  CHECK_MF(Configure(encoder.Get(), true));
  CHECK_MF(Configure(encoder.Get(), false));
  MFT_OUTPUT_STREAM_INFO info{};
  CHECK_MF(encoder->GetOutputStreamInfo(0, &info));
  CHECK_MF(encoder->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0));
  CHECK_MF(encoder->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0));
  for (DWORD offset = 0; offset < length; offset += kFrameBytes) {
    const DWORD count = (std::min)(length - offset, kFrameBytes);
    ComPtr<IMFSample> sample;
    ComPtr<IMFMediaBuffer> buffer;
    CHECK_MF(MFCreateSample(&sample));
    CHECK_MF(MFCreateMemoryBuffer(kFrameBytes, &buffer));
    BYTE* bytes = nullptr;
    CHECK_MF(buffer->Lock(&bytes, nullptr, nullptr));
    memcpy(bytes, pcm + offset, count);
    memset(bytes + count, 0, kFrameBytes - count);
    CHECK_MF(buffer->Unlock());
    CHECK_MF(buffer->SetCurrentLength(kFrameBytes));
    CHECK_MF(sample->AddBuffer(buffer.Get()));
    const LONGLONG start = offset * 5000000LL / kRate;
    const LONGLONG end = (offset + kFrameBytes) * 5000000LL / kRate;
    CHECK_MF(sample->SetSampleTime(start));
    CHECK_MF(sample->SetSampleDuration(end - start));
    CHECK_MF(encoder->ProcessInput(0, sample.Get(), 0));
    CHECK_MF(ReadFrames(encoder.Get(), info.cbSize, output, capacity, written));
  }
  CHECK_MF(encoder->ProcessMessage(MFT_MESSAGE_NOTIFY_END_OF_STREAM, 0));
  CHECK_MF(encoder->ProcessMessage(MFT_MESSAGE_COMMAND_DRAIN, 0));
  return ReadFrames(encoder.Get(), info.cbSize, output, capacity, written);
}
#undef CHECK_MF
}  // namespace

extern "C" __declspec(dllexport) uint32_t MaximEncodeVoice(
    const uint8_t* pcm, uint32_t length, uint8_t* output, uint32_t capacity) {
  if (!pcm || !length || length % 2 || length > kRate * 2 * 301 || !output ||
      !capacity) {
    return 0;
  }
  if (FAILED(CoInitializeEx(nullptr, COINIT_MULTITHREADED))) return 0;
  DWORD written = 0;
  if (SUCCEEDED(MFStartup(MF_VERSION, MFSTARTUP_NOSOCKET))) {
    if (FAILED(Encode(pcm, length, output, capacity, written))) written = 0;
    MFShutdown();
  }
  CoUninitialize();
  return written;
}
