#pragma once
#include <cstdint>
#include <filesystem>
#include <memory>

class AudioDecoder {
public:
    virtual ~AudioDecoder() = default;
    virtual uint32_t sample_rate() const = 0;
    virtual uint64_t frames() const = 0;
    virtual bool read(uint64_t first, uint32_t count, float* stereo) = 0;
};
std::unique_ptr<AudioDecoder> open_wav(const std::filesystem::path&);
