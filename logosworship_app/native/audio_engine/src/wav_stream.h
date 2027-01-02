#pragma once
#include "decoder.h"

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <mutex>
#include <thread>
#include <utility>

class WavStream {
public:
    static constexpr uint32_t block_frames = 512;
    static constexpr uint64_t none = UINT64_MAX;
    struct Frame { float mr_left, mr_right, vocal_left, vocal_right; };

    WavStream(std::unique_ptr<AudioDecoder> mr, std::unique_ptr<AudioDecoder> vocal, int64_t offset)
        : mr_(std::move(mr)), vocal_(std::move(vocal)), offset_(offset),
          rolling_(blocks(mr_->sample_rate() * 4)), preroll_(blocks(mr_->sample_rate() * 3 / 4)),
          rewind_blocks_(mr_->sample_rate() / 2 / block_frames) {}

    ~WavStream() {
        {
            std::lock_guard<std::mutex> lock(wake_mutex_);
            stop_.store(true, std::memory_order_release);
        }
        wake_.notify_one();
        if (worker_.joinable()) worker_.join();
    }

    bool start(uint64_t initial_cursor = 0) {
        cursor_block_.store(initial_cursor / block_frames, std::memory_order_relaxed);
        fill_range(rolling_, initial_cursor / block_frames);
        if (failed()) return false;
        worker_ = std::thread([this] { run(); });
        return true;
    }

    uint64_t frames() const { return mr_->frames(); }
    void set_cursor(uint64_t cursor) {
        const auto block = cursor / block_frames;
        if (cursor_block_.load(std::memory_order_relaxed) != block) {
            cursor_block_.store(block, std::memory_order_relaxed);
            signal();
        } else if (dirty_.load(std::memory_order_acquire)) {
            wake_worker();
        }
    }

    void prefetch(uint64_t frame) {
        jump_.store(frame, std::memory_order_relaxed);
        signal();
    }

    bool failed() const { return failed_.load(std::memory_order_relaxed); }
    uint64_t worker_passes() const { return worker_passes_.load(std::memory_order_relaxed); }

    bool read(uint64_t frame, Frame& value) {
        if (read(rolling_, frame, value) || read(preroll_, frame, value)) return true;
        wake_worker();
        return false;
    }

private:
    struct Slot {
        uint64_t block = none;
        uint32_t owner = UINT32_MAX;
        std::array<float, block_frames * 2> mr{}, vocal{};
    };

    struct Cache {
        explicit Cache(uint32_t count)
            : size(count), table_(std::make_unique<std::atomic<uint32_t>[]>(count)),
              slots(std::make_unique<Slot[]>(count + 2)), spare{count, count + 1} {
            for (uint32_t i = 0; i < count; ++i) {
                table_[i].store(i, std::memory_order_relaxed);
                slots[i].owner = i;
            }
        }
        const uint32_t size;
        std::unique_ptr<std::atomic<uint32_t>[]> table_;
        std::unique_ptr<Slot[]> slots;
        std::array<uint32_t, 2> spare;
        std::atomic<uint32_t> reader_in_use_{UINT32_MAX};
    };

    static uint32_t blocks(uint32_t frames) { return (frames + block_frames - 1) / block_frames; }

    static bool read(Cache& cache, uint64_t frame, Frame& value) {
        const uint64_t block = frame / block_frames;
        const uint32_t cell = uint32_t(block % cache.size);
        // Pin the table cell before loading its slot. A writer can publish a
        // replacement while pinned, but cannot reuse a retired slot from that cell.
        cache.reader_in_use_.store(cell);
        const auto& slot = cache.slots[cache.table_[cell].load()];
        const bool available = slot.block == block;
        if (available) {
            const auto i = (frame % block_frames) * 2;
            value = {slot.mr[i], slot.mr[i + 1], slot.vocal[i], slot.vocal[i + 1]};
        }
        cache.reader_in_use_.store(UINT32_MAX);
        return available;
    }

    void signal() {
        dirty_.store(true, std::memory_order_release);
        wake_worker();
    }

    void wake_worker() {
        if (wake_mutex_.try_lock()) {
            wake_mutex_.unlock();
            wake_.notify_one();
        }
        // If the worker is entering its wait, the next render frame retries
        // while dirty is set. No render call waits on the mutex.
    }

    void run() {
        bool retry = false;
        bool recently_active = false;
        for (;;) {
            {
                std::unique_lock<std::mutex> lock(wake_mutex_);
                const auto ready = [this] { return stop_.load() || dirty_.load(); };
                if (retry || recently_active) wake_.wait_for(lock, std::chrono::milliseconds(24), ready);
                else wake_.wait(lock, ready);
                if (stop_.load()) return;
                if (!dirty_.exchange(false, std::memory_order_acq_rel) && !retry) {
                    recently_active = false;
                    continue;
                }
                recently_active = true;
            }
            worker_passes_.fetch_add(1, std::memory_order_relaxed);
            const auto target = jump_.load(std::memory_order_relaxed);
            const bool preroll_ready = target == none || fill_range(preroll_, target / block_frames);
            const auto block = cursor_block_.load(std::memory_order_relaxed);
            const auto start = block > rewind_blocks_ ? block - rewind_blocks_ : 0;
            const bool rolling_ready = fill_range(rolling_, start);
            retry = !failed() && (!preroll_ready || !rolling_ready);
        }
    }

    bool fill_range(Cache& cache, uint64_t first_block) {
        bool complete = true;
        for (uint64_t id = first_block; id < first_block + cache.size && id * block_frames < frames(); ++id) {
            if (stop_.load(std::memory_order_relaxed)) break;
            const uint32_t cell = uint32_t(id % cache.size);
            const auto current = cache.table_[cell].load();
            if (cache.slots[current].block == id) continue;
            const auto pinned = cache.reader_in_use_.load();
            auto spare = std::find_if(cache.spare.begin(), cache.spare.end(), [&](uint32_t index) {
                return cache.slots[index].owner == UINT32_MAX || cache.slots[index].owner != pinned;
            });
            if (spare == cache.spare.end()) {
                complete = false;
                continue;
            }
            auto& slot = cache.slots[*spare];
            const uint64_t first = id * block_frames;
            const uint32_t count = uint32_t(std::min<uint64_t>(block_frames, frames() - first));
            std::fill(slot.vocal.begin(), slot.vocal.end(), 0.0f);
            bool ok = mr_->read(first, count, slot.mr.data());
            if (vocal_) {
                const auto begin = std::max<int64_t>(0, int64_t(first) - offset_);
                const auto end = std::min<int64_t>(int64_t(vocal_->frames()), int64_t(first + count) - offset_);
                if (end > begin) {
                    const auto destination = size_t(begin + offset_ - int64_t(first)) * 2;
                    ok = vocal_->read(uint64_t(begin), uint32_t(end - begin), slot.vocal.data() + destination) && ok;
                }
            }
            if (!ok) {
                failed_.store(true, std::memory_order_relaxed);
                return false;
            }
            slot.owner = cell;
            slot.block = id;
            cache.table_[cell].store(*spare);
            *spare = current;
        }
        return complete;
    }

    std::unique_ptr<AudioDecoder> mr_, vocal_;
    const int64_t offset_;
    Cache rolling_, preroll_;
    const uint32_t rewind_blocks_;
    std::atomic<uint64_t> cursor_block_{0}, jump_{none}, worker_passes_{0};
    std::atomic<bool> stop_{false}, failed_{false}, dirty_{false};
    std::mutex wake_mutex_;
    std::condition_variable wake_;
    std::thread worker_;
};

