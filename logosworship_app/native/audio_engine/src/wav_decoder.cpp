#include "decoder.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <fstream>

namespace {
uint32_t little(const unsigned char* p, unsigned bytes) {
    uint32_t value = 0;
    for (unsigned i = 0; i < bytes; ++i) value |= uint32_t(p[i]) << (8 * i);
    return value;
}

float sample(const unsigned char* p, unsigned bytes, bool floating) {
    const auto word = little(p, bytes);
    if (floating) {
        float value;
        std::memcpy(&value, &word, sizeof(value));
        return std::isfinite(value) ? std::clamp(value, -1.0f, 1.0f) : 0.0f;
    }
    const auto scale = int32_t(1u << (bytes * 8 - 1));
    const auto value = int32_t(word) - ((word & scale) ? 2 * scale : 0);
    return float(value) / float(scale);
}

class WavDecoder final : public AudioDecoder {
public:
    bool open(const std::filesystem::path& path) {
        file.open(path, std::ios::binary | std::ios::ate);
        if (!file) return false;
        const auto size = file.tellg();
        file.seekg(0);
        std::array<unsigned char, 40> bytes{};
        if (!read(file, bytes.data(), 12) || std::memcmp(bytes.data(), "RIFF", 4) ||
            std::memcmp(bytes.data() + 8, "WAVE", 4)) return false;
        const uint64_t limit = 8ull + little(bytes.data() + 4, 4);
        if (limit < 12 || limit > uint64_t(size)) return false;

        uint64_t data_start = 0;
        uint32_t data_size = 0, format = 0, channels = 0, bits = 0, align = 0, rate = 0;
        bool have_format = false;
        for (uint64_t pos = 12; pos + 8 <= limit;) {
            file.seekg(std::streamoff(pos));
            if (!read(file, bytes.data(), 8)) return false;
            const auto length = little(bytes.data() + 4, 4);
            const auto start = pos + 8;
            pos = start + length + (length & 1);
            if (pos > limit) return false;
            if (!have_format && !std::memcmp(bytes.data(), "fmt ", 4)) {
                if (length < 16 || !read(file, bytes.data(), std::min(length, 40u))) return false;
                format = little(bytes.data(), 2);
                channels = little(bytes.data() + 2, 2);
                rate = little(bytes.data() + 4, 4);
                align = little(bytes.data() + 12, 2);
                bits = little(bytes.data() + 14, 2);
                if (format == 0xfffe) {
                    constexpr unsigned char guid_tail[] = {0,0,0,0,16,0,128,0,0,170,0,56,155,113};
                    if (length < 40 || little(bytes.data() + 16, 2) < 22 ||
                        little(bytes.data() + 18, 2) != bits ||
                        std::memcmp(bytes.data() + 26, guid_tail, sizeof(guid_tail))) return false;
                    format = little(bytes.data() + 24, 2);
                }
                have_format = true;
            } else if (!data_start && !std::memcmp(bytes.data(), "data", 4)) {
                data_start = start;
                data_size = length;
            }
        }
        const auto width = bits / 8;
        const bool supported = (format == 1 && (bits == 16 || bits == 24)) || (format == 3 && bits == 32);
        if (!supported || channels < 1 || channels > 2 || rate == 0 ||
            align != channels * width || !data_size || data_size % align) return false;

        frame_count = data_size / align;
        offset = data_start;
        stride = align;
        channel_count = channels;
        sample_width = width;
        hz = rate;
        floating = format == 3;
        return true;
    }

    uint32_t sample_rate() const override { return hz; }
    uint64_t frames() const override { return frame_count; }

    bool read(uint64_t first, uint32_t count, float* stereo) override {
        if (first > frame_count || count > frame_count - first) return false;
        file.clear();
        file.seekg(std::streamoff(offset + first * stride));
        std::array<unsigned char, 8192> block{};
        for (uint32_t base = 0; base < count;) {
            const uint32_t batch = std::min(count - base, uint32_t(block.size()) / stride);
            if (!read(file, block.data(), batch * stride)) return false;
            for (uint32_t i = 0; i < batch; ++i) {
                const auto* frame = block.data() + i * stride;
                const auto output = size_t(base + i) * 2;
                stereo[output] = sample(frame, sample_width, floating);
                stereo[output + 1] = channel_count == 1 ? stereo[output] :
                    sample(frame + sample_width, sample_width, floating);
            }
            base += batch;
        }
        return true;
    }
private:
    std::ifstream file;
    uint64_t frame_count = 0, offset = 0;
    uint32_t stride = 0, channel_count = 0, sample_width = 0, hz = 0;
    bool floating = false;

    static bool read(std::ifstream& file, unsigned char* buffer, uint32_t size) {
        return bool(file.read(reinterpret_cast<char*>(buffer), size));
    }
};
}

std::unique_ptr<AudioDecoder> open_wav(const std::filesystem::path& path) {
    auto decoder = std::make_unique<WavDecoder>();
    if (!decoder->open(path)) return {};
    return decoder;
}

