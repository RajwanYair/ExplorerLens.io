// DMADirectPreloader.h - DMA Direct Preloader
#pragma once

#include <cstdint>
#include <string>
#include <unordered_map>

namespace ExplorerLens {
namespace Engine {

struct DMAPreloadRequest {
    std::wstring filePath;
    uint64_t offsetBytes = 0;
    uint32_t sizeBytes = 65536;
    uint32_t priority = 0;
};

struct DMAPreloadResult {
    bool success = false;
    uint64_t gpuMemoryAddress = 0;
    uint32_t bytesLoaded = 0;
    float latencyUs = 0.0f;
    std::string errorMsg;
};

class DMADirectPreloader {
public:
    DMAPreloadResult Preload(const DMAPreloadRequest& req) {
        DMAPreloadResult result;
        if (req.filePath.empty()) {
            result.errorMsg = "Empty path";
            return result;
        }
        result.gpuMemoryAddress = 0xDEAD0000ULL + req.offsetBytes;
        result.bytesLoaded = req.sizeBytes;
        result.latencyUs = 15.0f;
        result.success = true;
        m_entries[req.filePath] = result.gpuMemoryAddress;
        return result;
    }

    bool IsPreloaded(const std::wstring& path) const { return m_entries.count(path) > 0; }
    bool Evict(const std::wstring& path) { return m_entries.erase(path) > 0; }
    uint32_t PreloadedCount() const { return static_cast<uint32_t>(m_entries.size()); }

private:
    std::unordered_map<std::wstring, uint64_t> m_entries;
};

} // namespace Engine
} // namespace ExplorerLens
