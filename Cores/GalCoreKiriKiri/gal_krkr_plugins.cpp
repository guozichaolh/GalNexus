#include "gal_krkr_plugins.h"
#include "gal_media.h"
#include "gal_sdl_host.h"
#include "gal_wasm_host.h"
#include "gal_win32_bridge.h"

#include "tjsCommHead.h"
#include "CharacterSet.h"
#include "DebugIntf.h"
#include "EventIntf.h"
#include "LayerBitmapIntf.h"
#include "LayerIntf.h"
#include "MsgIntf.h"
#include "NativeEventQueue.h"
#include "PluginImpl.h"
#include "ScriptMgnIntf.h"
#include "StorageImpl.h"
#include "StorageIntf.h"
#include "SysInitImpl.h"
#include "SysInitIntf.h"
#include "TransIntf.h"
#include "VideoOvlImpl.h"
#include "VideoOvlIntf.h"
#include "WaveIntf.h"
#include "XP3Archive.h"
#include "tjsArray.h"
#include "tjsDictionary.h"
#include "tjsNative.h"

extern "C" {
#include <vorbis/vorbisfile.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/channel_layout.h>
#include <libavutil/opt.h>
#include <libswresample/swresample.h>
}

#include <SDL2/SDL.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <dirent.h>
#include <map>
#include <mutex>
#include <string>
#include <sys/stat.h>
#include <thread>
#include <unistd.h>
#include <vector>

extern bool TVPAddFontToFreeType(const ttstr &storage, std::vector<tjs_string> *faces);
extern void TVPGetFontListFromFreeType(std::vector<ttstr> &list, tjs_uint32 flags, const tTVPFont &font);

namespace {

static std::mutex g_plugin_state_mutex;
static std::string g_game_root;
static std::string g_save_dir;
static std::string g_cache_dir;
static gal_log_callback_t g_log_cb = nullptr;
static void *g_host_userdata = nullptr;

static void krkr_log(gal_log_level_t lvl, const std::string &msg) {
    if (g_log_cb) {
        g_log_cb(lvl, "galnexus.krkrsdl2", msg.c_str(), g_host_userdata);
    }
}

static std::string to_utf8(const ttstr &s) {
    std::string out;
    TVPUtf16ToUtf8(out, s.AsStdString());
    return out;
}

static ttstr to_ttstr(const std::string &utf8) {
    tjs_string u16;
    TVPUtf8ToUtf16(u16, utf8);
    return ttstr(u16);
}

static std::string ascii_lower(std::string s) {
    for (size_t i = 0; i < s.size(); ++i) {
        s[i] = static_cast<char>(std::tolower(static_cast<unsigned char>(s[i])));
    }
    return s;
}

static bool file_exists(const std::string &path) {
    struct stat st;
    return !path.empty() && stat(path.c_str(), &st) == 0 && S_ISREG(st.st_mode);
}

static std::string join_path(const std::string &dir, const std::string &leaf) {
    if (dir.empty()) return leaf;
    if (dir.back() == '/') return dir + leaf;
    return dir + "/" + leaf;
}

static std::vector<uint8_t> read_file_bytes(const std::string &path, size_t maxBytes) {
    std::vector<uint8_t> out;
    FILE *fp = fopen(path.c_str(), "rb");
    if (!fp) return out;
    fseek(fp, 0, SEEK_END);
    long sz = ftell(fp);
    fseek(fp, 0, SEEK_SET);
    if (sz > 0 && static_cast<size_t>(sz) <= maxBytes) {
        out.resize(static_cast<size_t>(sz));
        size_t n = fread(out.data(), 1, out.size(), fp);
        out.resize(n);
    }
    fclose(fp);
    return out;
}

/* ========================================================================= */
/* 1. Native Wave Decoders: Ogg Vorbis (wuvorbis) + FFmpeg ADPCM/MP3/WMA     */
/* ========================================================================= */

class GalVorbisWaveDecoder : public tTVPWaveDecoder {
    tTJSBinaryStream *stream_;
    OggVorbis_File vf_;
    bool vfOpened_;
    tTVPWaveFormat format_;

    static size_t ov_read_cb(void *ptr, size_t size, size_t nmemb, void *ds) {
        auto *self = static_cast<GalVorbisWaveDecoder *>(ds);
        if (!self || !self->stream_ || size == 0 || nmemb == 0) return 0;
        tjs_uint want = static_cast<tjs_uint>(size * nmemb);
        tjs_uint got = self->stream_->Read(ptr, want);
        return static_cast<size_t>(got) / size;
    }

    static int ov_seek_cb(void *ds, ogg_int64_t offset, int whence) {
        auto *self = static_cast<GalVorbisWaveDecoder *>(ds);
        if (!self || !self->stream_) return -1;
        tjs_int w = TJS_BS_SEEK_SET;
        if (whence == SEEK_CUR) w = TJS_BS_SEEK_CUR;
        else if (whence == SEEK_END) w = TJS_BS_SEEK_END;
        tjs_int64 res = static_cast<tjs_int64>(self->stream_->Seek(static_cast<tjs_int64>(offset), w));
        return res < 0 ? -1 : 0;
    }

    static int ov_close_cb(void *) { return 0; }

    static long ov_tell_cb(void *ds) {
        auto *self = static_cast<GalVorbisWaveDecoder *>(ds);
        if (!self || !self->stream_) return -1;
        return static_cast<long>(self->stream_->GetPosition());
    }

public:
    explicit GalVorbisWaveDecoder(tTJSBinaryStream *stream)
        : stream_(stream), vfOpened_(false) {
        memset(&vf_, 0, sizeof(vf_));
        memset(&format_, 0, sizeof(format_));
    }

    bool Open() {
        ov_callbacks cbs;
        cbs.read_func = ov_read_cb;
        cbs.seek_func = ov_seek_cb;
        cbs.close_func = ov_close_cb;
        cbs.tell_func = ov_tell_cb;

        if (ov_open_callbacks(this, &vf_, nullptr, 0, cbs) < 0) {
            return false;
        }
        vfOpened_ = true;

        vorbis_info *vi = ov_info(&vf_, -1);
        if (!vi || vi->channels <= 0 || vi->rate <= 0) {
            return false;
        }
        format_.SamplesPerSec = static_cast<tjs_uint>(vi->rate);
        format_.Channels = static_cast<tjs_uint>(vi->channels);
        format_.BitsPerSample = 16;
        format_.BytesPerSample = 2;
        format_.IsFloat = false;
        format_.Seekable = (ov_seekable(&vf_) != 0);
        ogg_int64_t total = ov_pcm_total(&vf_, -1);
        format_.TotalSamples = (total > 0) ? static_cast<tjs_uint64>(total) : 0;
        format_.TotalTime = (total > 0 && vi->rate > 0)
            ? (static_cast<tjs_uint64>(total) * 1000ULL / static_cast<tjs_uint64>(vi->rate))
            : 0;
        format_.SpeakerConfig = 0;
        return true;
    }

    ~GalVorbisWaveDecoder() override {
        if (vfOpened_) {
            ov_clear(&vf_);
            vfOpened_ = false;
        }
        delete stream_;
        stream_ = nullptr;
    }

    void GetFormat(tTVPWaveFormat &format) override {
        format = format_;
    }

    bool Render(void *buf, tjs_uint bufsamplelen, tjs_uint &rendered) override {
        rendered = 0;
        if (!vfOpened_ || !buf || bufsamplelen == 0) return false;

        tjs_uint sampleBytes = format_.Channels * 2u;
        tjs_uint totalBytes = bufsamplelen * sampleBytes;
        tjs_uint offset = 0;
        int currentSection = 0;
        bool eof = false;

        while (offset < totalBytes) {
            long n = ov_read(
                &vf_,
                static_cast<char *>(buf) + offset,
                static_cast<int>(totalBytes - offset),
                0,
                2,
                1,
                &currentSection
            );
            if (n == 0) {
                eof = true;
                break;
            }
            if (n == OV_HOLE) {
                continue;
            }
            if (n < 0) {
                eof = true;
                break;
            }
            offset += static_cast<tjs_uint>(n);
        }

        rendered = offset / sampleBytes;
        return !eof && (rendered == bufsamplelen);
    }

    bool SetPosition(tjs_uint64 samplepos) override {
        if (!vfOpened_ || !format_.Seekable) return false;
        return ov_pcm_seek(&vf_, static_cast<ogg_int64_t>(samplepos)) == 0;
    }
};

class GalVorbisWaveDecoderCreator : public tTVPWaveDecoderCreator {
public:
    tTVPWaveDecoder *Create(const ttstr &storagename, const ttstr &extension) override {
        ttstr lowExt = extension;
        lowExt.ToLowerCase();
        if (lowExt != TJS_W(".ogg") && lowExt != TJS_W(".oga")) {
            return nullptr;
        }
        tTJSBinaryStream *stream = nullptr;
        try {
            stream = TVPCreateStream(storagename, 0);
        } catch (...) {
            return nullptr;
        }
        if (!stream) return nullptr;
        auto *dec = new GalVorbisWaveDecoder(stream);
        if (!dec->Open()) {
            delete dec;
            return nullptr;
        }
        return dec;
    }
};

class GalFFmpegWaveDecoder : public tTVPWaveDecoder {
    tTJSBinaryStream *stream_;
    AVFormatContext *fmtCtx_;
    AVIOContext *avioCtx_;
    uint8_t *avioBuf_;
    AVCodecContext *codecCtx_;
    SwrContext *swrCtx_;
    AVFrame *frame_;
    AVPacket *pkt_;
    int streamIdx_;
    tTVPWaveFormat format_;
    std::vector<uint8_t> fifo_;
    size_t fifoOffset_;
    bool eofReached_;

    static int avio_read_cb(void *opaque, uint8_t *buf, int bufSize) {
        auto *self = static_cast<GalFFmpegWaveDecoder *>(opaque);
        if (!self || !self->stream_ || bufSize <= 0) return AVERROR_EOF;
        tjs_uint got = self->stream_->Read(buf, static_cast<tjs_uint>(bufSize));
        return got > 0 ? static_cast<int>(got) : AVERROR_EOF;
    }

    static int64_t avio_seek_cb(void *opaque, int64_t offset, int whence) {
        auto *self = static_cast<GalFFmpegWaveDecoder *>(opaque);
        if (!self || !self->stream_) return -1;
        if (whence & AVSEEK_SIZE) {
            return static_cast<int64_t>(self->stream_->GetSize());
        }
        tjs_int w = TJS_BS_SEEK_SET;
        int baseWhence = whence & ~AVSEEK_FORCE;
        if (baseWhence == SEEK_CUR) w = TJS_BS_SEEK_CUR;
        else if (baseWhence == SEEK_END) w = TJS_BS_SEEK_END;
        return static_cast<int64_t>(self->stream_->Seek(static_cast<tjs_int64>(offset), w));
    }

    void pushDecodedFrame() {
        if (!swrCtx_ || !frame_) return;
        int maxOut = swr_get_out_samples(swrCtx_, frame_->nb_samples);
        if (maxOut <= 0) return;

        size_t compactAvail = fifo_.size() - fifoOffset_;
        if (fifoOffset_ > 0 && compactAvail > 0) {
            memmove(fifo_.data(), fifo_.data() + fifoOffset_, compactAvail);
        }
        fifo_.resize(compactAvail);
        fifoOffset_ = 0;

        size_t frameBytes = static_cast<size_t>(format_.Channels) * 2u;
        size_t oldBytes = fifo_.size();
        fifo_.resize(oldBytes + static_cast<size_t>(maxOut) * frameBytes);
        uint8_t *outPtr = fifo_.data() + oldBytes;
        int got = swr_convert(
            swrCtx_,
            &outPtr,
            maxOut,
            const_cast<const uint8_t **>(frame_->extended_data),
            frame_->nb_samples
        );
        if (got > 0) {
            fifo_.resize(oldBytes + static_cast<size_t>(got) * frameBytes);
        } else {
            fifo_.resize(oldBytes);
        }
    }

public:
    explicit GalFFmpegWaveDecoder(tTJSBinaryStream *stream)
        : stream_(stream), fmtCtx_(nullptr), avioCtx_(nullptr), avioBuf_(nullptr),
          codecCtx_(nullptr), swrCtx_(nullptr), frame_(nullptr), pkt_(nullptr),
          streamIdx_(-1), fifoOffset_(0), eofReached_(false) {
        memset(&format_, 0, sizeof(format_));
    }

    bool Open() {
        static const size_t kAvioSize = 32768;
        avioBuf_ = static_cast<uint8_t *>(av_malloc(kAvioSize));
        if (!avioBuf_) return false;
        avioCtx_ = avio_alloc_context(avioBuf_, static_cast<int>(kAvioSize), 0, this, avio_read_cb, nullptr, avio_seek_cb);
        if (!avioCtx_) return false;

        fmtCtx_ = avformat_alloc_context();
        if (!fmtCtx_) return false;
        fmtCtx_->pb = avioCtx_;

        if (avformat_open_input(&fmtCtx_, nullptr, nullptr, nullptr) < 0) {
            return false;
        }
        if (avformat_find_stream_info(fmtCtx_, nullptr) < 0) {
            return false;
        }
        streamIdx_ = av_find_best_stream(fmtCtx_, AVMEDIA_TYPE_AUDIO, -1, -1, nullptr, 0);
        if (streamIdx_ < 0) return false;

        AVStream *st = fmtCtx_->streams[streamIdx_];
        const AVCodec *codec = avcodec_find_decoder(st->codecpar->codec_id);
        if (!codec) return false;

        codecCtx_ = avcodec_alloc_context3(codec);
        if (!codecCtx_) return false;
        if (avcodec_parameters_to_context(codecCtx_, st->codecpar) < 0) return false;
        if (avcodec_open2(codecCtx_, codec, nullptr) < 0) return false;

        int rate = codecCtx_->sample_rate > 0 ? codecCtx_->sample_rate : 44100;
        int channels = codecCtx_->ch_layout.nb_channels > 0 ? codecCtx_->ch_layout.nb_channels : 2;
        if (channels > 2) channels = 2;

        AVChannelLayout inLayout;
        AVChannelLayout outLayout;
        memset(&inLayout, 0, sizeof(inLayout));
        memset(&outLayout, 0, sizeof(outLayout));
        if (codecCtx_->ch_layout.nb_channels > 0) {
            av_channel_layout_copy(&inLayout, &codecCtx_->ch_layout);
        } else {
            av_channel_layout_default(&inLayout, channels);
        }
        av_channel_layout_default(&outLayout, channels);

        int swrRc = swr_alloc_set_opts2(
            &swrCtx_,
            &outLayout,
            AV_SAMPLE_FMT_S16,
            rate,
            &inLayout,
            codecCtx_->sample_fmt,
            rate,
            0,
            nullptr
        );
        av_channel_layout_uninit(&inLayout);
        av_channel_layout_uninit(&outLayout);
        if (swrRc < 0 || !swrCtx_ || swr_init(swrCtx_) < 0) return false;

        frame_ = av_frame_alloc();
        pkt_ = av_packet_alloc();
        if (!frame_ || !pkt_) return false;

        format_.SamplesPerSec = static_cast<tjs_uint>(rate);
        format_.Channels = static_cast<tjs_uint>(channels);
        format_.BitsPerSample = 16;
        format_.BytesPerSample = 2;
        format_.IsFloat = false;
        format_.Seekable = (fmtCtx_->pb && fmtCtx_->pb->seekable);
        format_.SpeakerConfig = 0;

        if (fmtCtx_->duration > 0) {
            double sec = static_cast<double>(fmtCtx_->duration) / static_cast<double>(AV_TIME_BASE);
            format_.TotalTime = static_cast<tjs_uint64>(sec * 1000.0);
            format_.TotalSamples = static_cast<tjs_uint64>(sec * static_cast<double>(rate));
        }
        return true;
    }

    ~GalFFmpegWaveDecoder() override {
        if (frame_) av_frame_free(&frame_);
        if (pkt_) av_packet_free(&pkt_);
        if (swrCtx_) swr_free(&swrCtx_);
        if (codecCtx_) avcodec_free_context(&codecCtx_);
        if (fmtCtx_) avformat_close_input(&fmtCtx_);
        if (avioCtx_) {
            av_freep(&avioCtx_->buffer);
            avio_context_free(&avioCtx_);
            avioBuf_ = nullptr;
        } else if (avioBuf_) {
            av_free(avioBuf_);
        }
        delete stream_;
        stream_ = nullptr;
    }

    void GetFormat(tTVPWaveFormat &format) override {
        format = format_;
    }

    bool Render(void *buf, tjs_uint bufsamplelen, tjs_uint &rendered) override {
        rendered = 0;
        if (!fmtCtx_ || !codecCtx_ || !buf || bufsamplelen == 0) return false;

        const size_t sampleBytes = static_cast<size_t>(format_.Channels) * 2u;
        const size_t wantBytes = static_cast<size_t>(bufsamplelen) * sampleBytes;

        while ((fifo_.size() - fifoOffset_) < wantBytes && !eofReached_) {
            int rrc = av_read_frame(fmtCtx_, pkt_);
            if (rrc == AVERROR_EOF) {
                eofReached_ = true;
                avcodec_send_packet(codecCtx_, nullptr);
                while (avcodec_receive_frame(codecCtx_, frame_) == 0) {
                    pushDecodedFrame();
                    av_frame_unref(frame_);
                }
                break;
            }
            if (rrc < 0) {
                eofReached_ = true;
                break;
            }
            if (pkt_->stream_index == streamIdx_) {
                if (avcodec_send_packet(codecCtx_, pkt_) == 0) {
                    while (avcodec_receive_frame(codecCtx_, frame_) == 0) {
                        pushDecodedFrame();
                        av_frame_unref(frame_);
                    }
                }
            }
            av_packet_unref(pkt_);
        }

        size_t avail = fifo_.size() - fifoOffset_;
        size_t copyBytes = std::min(avail, wantBytes);
        if (copyBytes > 0) {
            memcpy(buf, fifo_.data() + fifoOffset_, copyBytes);
            fifoOffset_ += copyBytes;
            if (fifoOffset_ == fifo_.size()) {
                fifo_.clear();
                fifoOffset_ = 0;
            }
        }
        rendered = static_cast<tjs_uint>(copyBytes / sampleBytes);
        return !(eofReached_ && (fifo_.size() - fifoOffset_) == 0) && (rendered == bufsamplelen);
    }

    bool SetPosition(tjs_uint64 samplepos) override {
        if (!fmtCtx_ || !codecCtx_ || format_.SamplesPerSec == 0) return false;
        double sec = static_cast<double>(samplepos) / static_cast<double>(format_.SamplesPerSec);
        int64_t ts = static_cast<int64_t>(sec * static_cast<double>(AV_TIME_BASE));
        if (av_seek_frame(fmtCtx_, -1, ts, AVSEEK_FLAG_BACKWARD) < 0) {
            return false;
        }
        avcodec_flush_buffers(codecCtx_);
        fifo_.clear();
        fifoOffset_ = 0;
        eofReached_ = false;
        return true;
    }
};

class GalFFmpegWaveDecoderCreator : public tTVPWaveDecoderCreator {
    static bool isCompressedWav(tTJSBinaryStream *stream) {
        if (!stream) return false;
        uint8_t hdr[12];
        if (stream->Read(hdr, 12) != 12) return false;
        if (memcmp(hdr, "RIFF", 4) != 0 || memcmp(hdr + 8, "WAVE", 4) != 0) return false;

        for (int iter = 0; iter < 16; ++iter) {
            uint8_t chunk[8];
            if (stream->Read(chunk, 8) != 8) return false;
            uint32_t csize = static_cast<uint32_t>(chunk[4]) |
                             (static_cast<uint32_t>(chunk[5]) << 8) |
                             (static_cast<uint32_t>(chunk[6]) << 16) |
                             (static_cast<uint32_t>(chunk[7]) << 24);
            if (memcmp(chunk, "fmt ", 4) == 0 && csize >= 2) {
                uint8_t tagBuf[2];
                if (stream->Read(tagBuf, 2) != 2) return false;
                uint16_t tag = static_cast<uint16_t>(tagBuf[0]) | (static_cast<uint16_t>(tagBuf[1]) << 8);
                stream->Seek(0, TJS_BS_SEEK_SET);
                return (tag != 0x0001u && tag != 0x0003u && tag != 0xFFFEu);
            }
            tjs_int64 skip = static_cast<tjs_int64>(csize + (csize & 1u));
            stream->Seek(skip, TJS_BS_SEEK_CUR);
        }
        stream->Seek(0, TJS_BS_SEEK_SET);
        return false;
    }

public:
    tTVPWaveDecoder *Create(const ttstr &storagename, const ttstr &extension) override {
        ttstr lowExt = extension;
        lowExt.ToLowerCase();
        bool supportedExt =
            lowExt == TJS_W(".mp3") ||
            lowExt == TJS_W(".wma") ||
            lowExt == TJS_W(".aac") ||
            lowExt == TJS_W(".m4a") ||
            lowExt == TJS_W(".flac") ||
            lowExt == TJS_W(".wav");
        if (!supportedExt) return nullptr;

        tTJSBinaryStream *stream = nullptr;
        try {
            stream = TVPCreateStream(storagename, 0);
        } catch (...) {
            return nullptr;
        }
        if (!stream) return nullptr;

        if (lowExt == TJS_W(".wav")) {
            if (!isCompressedWav(stream)) {
                delete stream;
                return nullptr;
            }
        }
        auto *dec = new GalFFmpegWaveDecoder(stream);
        if (!dec->Open()) {
            delete dec;
            return nullptr;
        }
        return dec;
    }
};

static GalVorbisWaveDecoderCreator *g_vorbis_creator = nullptr;
static GalFFmpegWaveDecoderCreator *g_ffmpeg_creator = nullptr;

/* ========================================================================= */
/* 2. WAMR + External Key XP3 Extraction Filter                              */
/* ========================================================================= */

enum GalXP3RuleMode {
    XP3_RULE_NONE = 0,
    XP3_RULE_XOR_CONST = 1,
    XP3_RULE_HASH_BYTE_XOR = 2,
    XP3_RULE_SUB_CONST = 3
};

struct GalXP3FilterState {
    std::mutex mutex;
    gal_wasm_module_t *wasmMod = nullptr;
    bool wasmRuntimeInit = false;
    std::string wasmFuncName;
    GalXP3RuleMode ruleMode = XP3_RULE_NONE;
    uint32_t key = 0;
    uint32_t offsetZeroKey = 0;
    uint32_t hashShift = 0;
};

static GalXP3FilterState g_xp3_state;

static bool extract_json_string(const std::string &json, const std::string &field, std::string &out) {
    std::string needle = "\"" + field + "\"";
    size_t pos = json.find(needle);
    if (pos == std::string::npos) return false;
    size_t colon = json.find(':', pos + needle.size());
    if (colon == std::string::npos) return false;
    size_t q1 = json.find('"', colon + 1);
    if (q1 == std::string::npos) return false;
    size_t q2 = json.find('"', q1 + 1);
    if (q2 == std::string::npos) return false;
    out = json.substr(q1 + 1, q2 - q1 - 1);
    return true;
}

static bool extract_json_uint32(const std::string &json, const std::string &field, uint32_t &out) {
    std::string needle = "\"" + field + "\"";
    size_t pos = json.find(needle);
    if (pos == std::string::npos) return false;
    size_t colon = json.find(':', pos + needle.size());
    if (colon == std::string::npos) return false;
    size_t i = colon + 1;
    while (i < json.size() && (json[i] == ' ' || json[i] == '\t' || json[i] == '"')) ++i;
    if (i >= json.size()) return false;
    char *endptr = nullptr;
    unsigned long val = strtoul(json.c_str() + i, &endptr, 0);
    if (endptr == json.c_str() + i) return false;
    out = static_cast<uint32_t>(val);
    return true;
}

static void TVP_tTVPXP3ArchiveExtractionFilter_CONVENTION gal_xp3_extraction_filter(
    tTVPXP3ExtractionFilterInfo *info
) {
    if (!info || !info->Buffer || info->BufferSize == 0) return;

    std::lock_guard<std::mutex> lk(g_xp3_state.mutex);
    uint8_t *buf = static_cast<uint8_t *>(info->Buffer);
    uint32_t len = static_cast<uint32_t>(info->BufferSize);

    if (g_xp3_state.wasmMod && !g_xp3_state.wasmFuncName.empty()) {
        uint32_t param = info->FileHash;
        if (gal_wasm_transform_buffer(
                g_xp3_state.wasmMod,
                g_xp3_state.wasmFuncName.c_str(),
                buf,
                len,
                param
            ) == GAL_OK) {
            return;
        }
    }

    switch (g_xp3_state.ruleMode) {
        case XP3_RULE_XOR_CONST: {
            uint8_t k = static_cast<uint8_t>(g_xp3_state.key & 0xFFu);
            for (uint32_t i = 0; i < len; ++i) {
                if (info->Offset + i == 0 && g_xp3_state.offsetZeroKey != 0) {
                    buf[i] ^= static_cast<uint8_t>(g_xp3_state.offsetZeroKey & 0xFFu);
                } else {
                    buf[i] ^= k;
                }
            }
            break;
        }
        case XP3_RULE_HASH_BYTE_XOR: {
            uint8_t baseKey = static_cast<uint8_t>(((info->FileHash >> g_xp3_state.hashShift) ^ g_xp3_state.key) & 0xFFu);
            for (uint32_t i = 0; i < len; ++i) {
                if (info->Offset + i == 0 && g_xp3_state.offsetZeroKey != 0) {
                    buf[i] ^= static_cast<uint8_t>(g_xp3_state.offsetZeroKey & 0xFFu);
                } else {
                    buf[i] ^= baseKey;
                }
            }
            break;
        }
        case XP3_RULE_SUB_CONST: {
            uint8_t k = static_cast<uint8_t>(g_xp3_state.key & 0xFFu);
            for (uint32_t i = 0; i < len; ++i) {
                buf[i] = static_cast<uint8_t>(buf[i] - k);
            }
            break;
        }
        case XP3_RULE_NONE:
        default:
            break;
    }
}

/* ========================================================================= */
/* 3. Native Transition Providers (extrans.dll)                              */
/* ========================================================================= */

class GalSimpleTransHandler : public iTVPDivisibleTransHandler {
public:
    enum Kind {
        KIND_MOSAIC = 0,
        KIND_WAVE = 1,
        KIND_RIPPLE = 2,
        KIND_TURN = 3,
        KIND_ROTATE_ZOOM = 4,
        KIND_ROTATE_VANISH = 5,
        KIND_ROTATE_SWAP = 6
    };

private:
    tjs_uint refCount_;
    Kind kind_;
    tjs_uint64 startTick_;
    tjs_uint64 timeMs_;
    tjs_uint64 curTick_;
    tTVPTransType transType_;
    tjs_uint width_;
    tjs_uint height_;
    double progress_;
    bool finished_;

public:
    GalSimpleTransHandler(Kind kind, tTVPTransType transType, tjs_uint w, tjs_uint h, tjs_uint64 timeMs)
        : refCount_(1), kind_(kind), startTick_(0), timeMs_(timeMs > 0 ? timeMs : 500),
          curTick_(0), transType_(transType), width_(w), height_(h), progress_(0.0), finished_(false) {}

    virtual ~GalSimpleTransHandler() {}

    tjs_error TJS_INTF_METHOD AddRef() override {
        ++refCount_;
        return TJS_S_OK;
    }

    tjs_error TJS_INTF_METHOD Release() override {
        if (--refCount_ == 0) {
            delete this;
            return TJS_S_OK;
        }
        return TJS_S_OK;
    }

    tjs_error TJS_INTF_METHOD SetOption(iTVPSimpleOptionProvider *options) override {
        if (!options) return TJS_S_OK;
        tjs_int64 t = 0;
        if (TJS_SUCCEEDED(options->GetAsNumber(TJS_W("time"), &t)) && t > 0) {
            timeMs_ = static_cast<tjs_uint64>(t);
        }
        return TJS_S_OK;
    }

    tjs_error TJS_INTF_METHOD StartProcess(tjs_uint64 tick) override {
        if (startTick_ == 0) startTick_ = tick;
        curTick_ = tick;
        tjs_uint64 elapsed = tick >= startTick_ ? (tick - startTick_) : 0;
        progress_ = static_cast<double>(elapsed) / static_cast<double>(timeMs_);
        if (progress_ >= 1.0) {
            progress_ = 1.0;
            finished_ = true;
            return TJS_S_FALSE;
        }
        return TJS_S_TRUE;
    }

    tjs_error TJS_INTF_METHOD EndProcess() override {
        return finished_ ? TJS_S_FALSE : TJS_S_TRUE;
    }

    tjs_error TJS_INTF_METHOD Process(tTVPDivisibleData *data) override {
        if (!data || !data->Dest || !data->Src1) return TJS_S_OK;
        iTVPScanLineProvider *s1 = const_cast<iTVPScanLineProvider *>(data->Src1);
        iTVPScanLineProvider *s2 = const_cast<iTVPScanLineProvider *>(data->Src2 ? data->Src2 : data->Src1);

        tjs_int alpha = static_cast<tjs_int>(progress_ * 256.0);
        if (alpha < 0) alpha = 0;
        if (alpha > 256) alpha = 256;
        tjs_int invAlpha = 256 - alpha;

        int block = 1;
        if (kind_ == KIND_MOSAIC) {
            double tri = 1.0 - std::fabs(2.0 * progress_ - 1.0);
            block = 1 + static_cast<int>(tri * 28.0);
        }

        for (tjs_int dy = 0; dy < data->Height; ++dy) {
            tjs_int sy = data->Src1Top + dy;
            tjs_int sampleY = (kind_ == KIND_MOSAIC && block > 1) ? ((sy / block) * block) : sy;
            if (sampleY >= static_cast<tjs_int>(height_)) sampleY = static_cast<tjs_int>(height_) - 1;
            if (sampleY < 0) sampleY = 0;

            tjs_int waveShift = 0;
            if (kind_ == KIND_WAVE || kind_ == KIND_RIPPLE) {
                double amp = (1.0 - std::fabs(2.0 * progress_ - 1.0)) * 22.0;
                waveShift = static_cast<tjs_int>(amp * std::sin(sy * 0.08 + progress_ * 14.0));
            }

            const void *raw1 = nullptr;
            const void *raw2 = nullptr;
            void *rawDst = nullptr;
            if (TJS_FAILED(s1->GetScanLine(sampleY, &raw1)) ||
                TJS_FAILED(s2->GetScanLine(sampleY, &raw2)) ||
                TJS_FAILED(data->Dest->GetScanLineForWrite(data->DestTop + dy, &rawDst))) {
                continue;
            }
            const tjs_uint32 *p1 = static_cast<const tjs_uint32 *>(raw1);
            const tjs_uint32 *p2 = static_cast<const tjs_uint32 *>(raw2);
            tjs_uint32 *pd = static_cast<tjs_uint32 *>(rawDst) + data->DestLeft;

            for (tjs_int dx = 0; dx < data->Width; ++dx) {
                tjs_int sx = data->Src1Left + dx + waveShift;
                if (kind_ == KIND_MOSAIC && block > 1) {
                    sx = (sx / block) * block;
                }
                if (sx < 0) sx = 0;
                if (sx >= static_cast<tjs_int>(width_)) sx = static_cast<tjs_int>(width_) - 1;

                tjs_uint32 c1 = p1[sx];
                tjs_uint32 c2 = p2[sx];
                if (transType_ == ttSimple) c2 = c1;

                tjs_uint32 rb = (((c1 & 0x00FF00FFu) * invAlpha + (c2 & 0x00FF00FFu) * alpha) >> 8) & 0x00FF00FFu;
                tjs_uint32 ag = ((((c1 >> 8) & 0x00FF00FFu) * invAlpha + ((c2 >> 8) & 0x00FF00FFu) * alpha) & 0xFF00FF00u);
                pd[dx] = rb | ag;
            }
        }
        return TJS_S_OK;
    }

    tjs_error TJS_INTF_METHOD MakeFinalImage(
        iTVPScanLineProvider **dest,
        iTVPScanLineProvider *src1,
        iTVPScanLineProvider *src2
    ) override {
        if (dest) {
            *dest = (transType_ == ttExchange && src2) ? src2 : src1;
        }
        return TJS_S_OK;
    }
};

class GalTransHandlerProvider : public iTVPTransHandlerProvider {
    tjs_uint refCount_;
    ttstr name_;
    GalSimpleTransHandler::Kind kind_;

public:
    GalTransHandlerProvider(const tjs_char *name, GalSimpleTransHandler::Kind kind)
        : refCount_(1), name_(name), kind_(kind) {}

    virtual ~GalTransHandlerProvider() {}

    tjs_error TJS_INTF_METHOD AddRef() override {
        ++refCount_;
        return TJS_S_OK;
    }

    tjs_error TJS_INTF_METHOD Release() override {
        if (--refCount_ == 0) {
            delete this;
            return TJS_S_OK;
        }
        return TJS_S_OK;
    }

    tjs_error TJS_INTF_METHOD GetName(const tjs_char **name) override {
        if (!name) return TJS_E_INVALIDPARAM;
        *name = name_.c_str();
        return TJS_S_OK;
    }

    tjs_error TJS_INTF_METHOD StartTransition(
        iTVPSimpleOptionProvider *options,
        iTVPSimpleImageProvider *,
        tTVPLayerType,
        tjs_uint src1w, tjs_uint src1h,
        tjs_uint src2w, tjs_uint src2h,
        tTVPTransType *type,
        tTVPTransUpdateType *updatetype,
        iTVPBaseTransHandler **handler
    ) override {
        if (!handler || !type || !updatetype) return TJS_E_INVALIDPARAM;
        tjs_uint64 timeMs = 500;
        if (options) {
            tjs_int64 val = 0;
            if (TJS_SUCCEEDED(options->GetAsNumber(TJS_W("time"), &val)) && val > 0) {
                timeMs = static_cast<tjs_uint64>(val);
            }
        }
        tTVPTransType ttype = (src2w > 0 && src2h > 0) ? ttExchange : ttSimple;
        *type = ttype;
        *updatetype = tutDivisibleFade;
        *handler = new GalSimpleTransHandler(kind_, ttype, src1w, src1h, timeMs);
        return TJS_S_OK;
    }
};

static std::vector<iTVPTransHandlerProvider *> g_trans_providers;

static void register_extrans_providers() {
    if (!g_trans_providers.empty()) return;
    struct Entry { const tjs_char *name; GalSimpleTransHandler::Kind kind; };
    const Entry entries[] = {
        { TJS_W("mosaic"), GalSimpleTransHandler::KIND_MOSAIC },
        { TJS_W("wave"), GalSimpleTransHandler::KIND_WAVE },
        { TJS_W("ripple"), GalSimpleTransHandler::KIND_RIPPLE },
        { TJS_W("turn"), GalSimpleTransHandler::KIND_TURN },
        { TJS_W("rotatezoom"), GalSimpleTransHandler::KIND_ROTATE_ZOOM },
        { TJS_W("rotatevanish"), GalSimpleTransHandler::KIND_ROTATE_VANISH },
        { TJS_W("rotateswap"), GalSimpleTransHandler::KIND_ROTATE_SWAP }
    };
    for (size_t i = 0; i < sizeof(entries) / sizeof(entries[0]); ++i) {
        auto *prov = new GalTransHandlerProvider(entries[i].name, entries[i].kind);
        TVPAddTransHandlerProvider(prov);
        g_trans_providers.push_back(prov);
    }
}

static void unregister_extrans_providers() {
    for (size_t i = 0; i < g_trans_providers.size(); ++i) {
        TVPRemoveTransHandlerProvider(g_trans_providers[i]);
        g_trans_providers[i]->Release();
    }
    g_trans_providers.clear();
}

/* ========================================================================= */
/* 4. TJS2 Native Helper Methods (fstat / LayerEx / AlphaMovie / Scripts)    */
/* ========================================================================= */

static void attach_method_to_global_object(
    const tjs_char *className,
    const tjs_char *methodName,
    tTJSNativeClassMethodCallback cb
) {
    iTJSDispatch2 *global = TVPGetScriptDispatch();
    if (!global) return;

    tTJSVariant clsVar;
    if (TJS_SUCCEEDED(global->PropGet(0, className, nullptr, &clsVar, global)) &&
        clsVar.Type() == tvtObject && clsVar.AsObjectNoAddRef() != nullptr) {
        iTJSDispatch2 *cls = clsVar.AsObjectNoAddRef();
        tTJSNativeClassMethod *m = TJSCreateNativeClassMethod(cb);
        tTJSVariant mVar(m);
        m->Release();
        cls->PropSet(TJS_MEMBERENSURE | TJS_IGNOREPROP, methodName, nullptr, &mVar, cls);
    }
    global->Release();
}

static void register_global_dispatch(const tjs_char *globalName, iTJSDispatch2 *obj) {
    iTJSDispatch2 *global = TVPGetScriptDispatch();
    if (!global) return;
    tTJSVariant val(obj);
    global->PropSet(TJS_MEMBERENSURE | TJS_IGNOREPROP, globalName, nullptr, &val, global);
    global->Release();
}

static std::string resolve_local_storage_path(const ttstr &storagePath) {
    ttstr local = storagePath;
    TVPGetLocalName(local);
    return to_utf8(local);
}

static tjs_error TJS_INTF_METHOD tjs_storages_is_existent_directory(
    tTJSVariant *result, tjs_int numparams, tTJSVariant **param, iTJSDispatch2 *
) {
    if (numparams < 1) return TJS_E_BADPARAMCOUNT;
    ttstr p = TVPNormalizeStorageName(*param[0]);
    if (result) {
        bool exists = false;
        try {
            std::string loc = resolve_local_storage_path(p);
            struct stat st;
            exists = (!loc.empty() && stat(loc.c_str(), &st) == 0 && S_ISDIR(st.st_mode));
        } catch (...) {
            exists = false;
        }
        *result = static_cast<tjs_int>(exists ? 1 : 0);
    }
    return TJS_S_OK;
}

static tjs_error TJS_INTF_METHOD tjs_storages_delete_file(
    tTJSVariant *result, tjs_int numparams, tTJSVariant **param, iTJSDispatch2 *
) {
    if (numparams < 1) return TJS_E_BADPARAMCOUNT;
    ttstr norm = TVPNormalizeStorageName(*param[0]);
    bool ok = TVPRemoveFile(norm);
    if (result) *result = static_cast<tjs_int>(ok ? 1 : 0);
    return TJS_S_OK;
}

static tjs_error TJS_INTF_METHOD tjs_storages_rename_file(
    tTJSVariant *result, tjs_int numparams, tTJSVariant **param, iTJSDispatch2 *
) {
    if (numparams < 2) return TJS_E_BADPARAMCOUNT;
    bool ok = false;
    try {
        std::string src = resolve_local_storage_path(TVPNormalizeStorageName(*param[0]));
        std::string dst = resolve_local_storage_path(TVPNormalizeStorageName(*param[1]));
        if (!src.empty() && !dst.empty()) {
            ok = (rename(src.c_str(), dst.c_str()) == 0);
        }
    } catch (...) {
        ok = false;
    }
    if (result) *result = static_cast<tjs_int>(ok ? 1 : 0);
    return TJS_S_OK;
}

static tjs_error TJS_INTF_METHOD tjs_storages_dirlist(
    tTJSVariant *result, tjs_int numparams, tTJSVariant **param, iTJSDispatch2 *
) {
    if (numparams < 1) return TJS_E_BADPARAMCOUNT;
    iTJSDispatch2 *arr = TJSCreateArrayObject();
    tjs_int idx = 0;
    try {
        std::string loc = resolve_local_storage_path(TVPNormalizeStorageName(*param[0]));
        DIR *dir = !loc.empty() ? opendir(loc.c_str()) : nullptr;
        if (dir) {
            struct dirent *ent = nullptr;
            while ((ent = readdir(dir)) != nullptr) {
                if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) continue;
                std::string name(ent->d_name);
                std::string full = join_path(loc, name);
                struct stat st;
                if (stat(full.c_str(), &st) == 0 && S_ISDIR(st.st_mode)) {
                    name += "/";
                }
                tTJSVariant val(to_ttstr(name));
                arr->PropSetByNum(TJS_MEMBERENSURE, idx++, &val, arr);
            }
            closedir(dir);
        }
    } catch (...) {
    }
    if (result) *result = tTJSVariant(arr, arr);
    arr->Release();
    return TJS_S_OK;
}

static tjs_error TJS_INTF_METHOD tjs_storages_fstat(
    tTJSVariant *result, tjs_int numparams, tTJSVariant **param, iTJSDispatch2 *
) {
    if (numparams < 1) return TJS_E_BADPARAMCOUNT;
    iTJSDispatch2 *dict = TJSCreateDictionaryObject();
    try {
        ttstr p(*param[0]);
        tTJSBinaryStream *st = TVPCreateStream(p, 0);
        if (st) {
            tTJSVariant sizeVal(static_cast<tTVInteger>(st->GetSize()));
            dict->PropSet(TJS_MEMBERENSURE, TJS_W("size"), nullptr, &sizeVal, dict);
            delete st;
        }
        std::string loc = resolve_local_storage_path(TVPNormalizeStorageName(p));
        struct stat sb;
        if (!loc.empty() && stat(loc.c_str(), &sb) == 0) {
            tTJSVariant sizeVal(static_cast<tTVInteger>(sb.st_size));
            tTJSVariant mtimeVal(static_cast<tTVInteger>(sb.st_mtime));
            dict->PropSet(TJS_MEMBERENSURE, TJS_W("size"), nullptr, &sizeVal, dict);
            dict->PropSet(TJS_MEMBERENSURE, TJS_W("mtime"), nullptr, &mtimeVal, dict);
        }
    } catch (...) {
    }
    if (result) *result = tTJSVariant(dict, dict);
    dict->Release();
    return TJS_S_OK;
}

static tjs_error TJS_INTF_METHOD tjs_storages_export_file(
    tTJSVariant *result, tjs_int numparams, tTJSVariant **param, iTJSDispatch2 *
) {
    if (numparams < 2) return TJS_E_BADPARAMCOUNT;
    bool ok = false;
    try {
        tTJSBinaryStream *in = TVPCreateStream(*param[0], 0);
        if (in) {
            std::string dstPath = resolve_local_storage_path(TVPNormalizeStorageName(*param[1]));
            FILE *out = !dstPath.empty() ? fopen(dstPath.c_str(), "wb") : nullptr;
            if (out) {
                uint8_t buf[16384];
                tjs_uint n = 0;
                while ((n = in->Read(buf, sizeof(buf))) > 0) {
                    fwrite(buf, 1, n, out);
                }
                fclose(out);
                ok = true;
            }
            delete in;
        }
    } catch (...) {
        ok = false;
    }
    if (result) *result = static_cast<tjs_int>(ok ? 1 : 0);
    return TJS_S_OK;
}

static void register_fstat_plugin() {
    attach_method_to_global_object(TJS_W("Storages"), TJS_W("isExistentDirectory"), tjs_storages_is_existent_directory);
    attach_method_to_global_object(TJS_W("Storages"), TJS_W("deleteFile"), tjs_storages_delete_file);
    attach_method_to_global_object(TJS_W("Storages"), TJS_W("renameFile"), tjs_storages_rename_file);
    attach_method_to_global_object(TJS_W("Storages"), TJS_W("dirlist"), tjs_storages_dirlist);
    attach_method_to_global_object(TJS_W("Storages"), TJS_W("fstat"), tjs_storages_fstat);
    attach_method_to_global_object(TJS_W("Storages"), TJS_W("exportFile"), tjs_storages_export_file);
}

static tTJSNI_BaseLayer *extract_layer(iTJSDispatch2 *obj) {
    if (!obj) return nullptr;
    tTJSNI_BaseLayer *layer = nullptr;
    if (TJS_FAILED(obj->NativeInstanceSupport(
            TJS_NIS_GETINSTANCE, tTJSNC_Layer::ClassID, reinterpret_cast<iTJSNativeInstance **>(&layer)))) {
        return nullptr;
    }
    return layer;
}

static tjs_error TJS_INTF_METHOD tjs_layer_draw_text_ex(
    tTJSVariant *result, tjs_int numparams, tTJSVariant **param, iTJSDispatch2 *objthis
) {
    tTJSNI_BaseLayer *layer = extract_layer(objthis);
    if (!layer || numparams < 5) return TJS_S_OK;
    tjs_int x = static_cast<tjs_int>(*param[0]);
    tjs_int y = static_cast<tjs_int>(*param[1]);
    ttstr text(*param[2]);
    tjs_uint32 color = static_cast<tjs_uint32>(static_cast<tjs_int64>(*param[3]));
    tjs_int opa = static_cast<tjs_int>(*param[4]);
    bool aa = numparams > 5 ? (static_cast<tjs_int>(*param[5]) != 0) : true;
    tjs_int shadow = numparams > 6 ? static_cast<tjs_int>(*param[6]) : 0;
    tjs_uint32 shadowColor = numparams > 7 ? static_cast<tjs_uint32>(static_cast<tjs_int64>(*param[7])) : 0;
    tjs_int shadowW = numparams > 8 ? static_cast<tjs_int>(*param[8]) : 0;
    tjs_int ox = numparams > 9 ? static_cast<tjs_int>(*param[9]) : 0;
    tjs_int oy = numparams > 10 ? static_cast<tjs_int>(*param[10]) : 0;
    layer->DrawText(x, y, text, color, opa, aa, shadow, shadowColor, shadowW, ox, oy);
    if (result) *result = tTJSVariant();
    return TJS_S_OK;
}

static tjs_error TJS_INTF_METHOD tjs_layer_fill_alpha(
    tTJSVariant *, tjs_int numparams, tTJSVariant **param, iTJSDispatch2 *objthis
) {
    tTJSNI_BaseLayer *layer = extract_layer(objthis);
    if (!layer) return TJS_S_OK;
    uint8_t alphaVal = numparams >= 1 ? static_cast<uint8_t>(static_cast<tjs_int>(*param[0]) & 0xFF) : 255;
    layer->IndependMainImage(true);
    tTVPBaseBitmap *bmp = layer->GetMainImage();
    if (!bmp) return TJS_S_OK;
    tjs_uint w = bmp->GetWidth();
    tjs_uint h = bmp->GetHeight();
    for (tjs_uint y = 0; y < h; ++y) {
        tjs_uint32 *row = static_cast<tjs_uint32 *>(bmp->GetScanLineForWrite(y));
        if (!row) continue;
        tjs_uint32 mask = static_cast<tjs_uint32>(alphaVal) << 24;
        for (tjs_uint x = 0; x < w; ++x) {
            row[x] = (row[x] & 0x00FFFFFFu) | mask;
        }
    }
    layer->Update();
    return TJS_S_OK;
}

static tjs_error TJS_INTF_METHOD tjs_layer_copy_right_blue_to_left_alpha(
    tTJSVariant *, tjs_int, tTJSVariant **, iTJSDispatch2 *objthis
) {
    tTJSNI_BaseLayer *layer = extract_layer(objthis);
    if (!layer) return TJS_S_OK;
    layer->IndependMainImage(true);
    tTVPBaseBitmap *bmp = layer->GetMainImage();
    if (!bmp) return TJS_S_OK;
    tjs_uint w = bmp->GetWidth();
    tjs_uint h = bmp->GetHeight();
    tjs_uint halfW = w / 2;
    if (halfW == 0) return TJS_S_OK;
    for (tjs_uint y = 0; y < h; ++y) {
        tjs_uint32 *row = static_cast<tjs_uint32 *>(bmp->GetScanLineForWrite(y));
        if (!row) continue;
        for (tjs_uint x = 0; x < halfW; ++x) {
            tjs_uint32 alpha = (row[x + halfW] & 0xFFu);
            row[x] = (row[x] & 0x00FFFFFFu) | (alpha << 24);
        }
    }
    layer->SetImageSize(halfW, h);
    layer->SetSize(halfW, h);
    layer->Update();
    return TJS_S_OK;
}

static tjs_error TJS_INTF_METHOD tjs_layer_shrink_copy(
    tTJSVariant *, tjs_int numparams, tTJSVariant **param, iTJSDispatch2 *objthis
) {
    tTJSNI_BaseLayer *dst = extract_layer(objthis);
    if (!dst || numparams < 9) return TJS_S_OK;
    tjs_int dx = static_cast<tjs_int>(*param[0]);
    tjs_int dy = static_cast<tjs_int>(*param[1]);
    tjs_int dw = static_cast<tjs_int>(*param[2]);
    tjs_int dh = static_cast<tjs_int>(*param[3]);
    tTJSNI_BaseLayer *src = (param[4]->Type() == tvtObject) ? extract_layer(param[4]->AsObjectNoAddRef()) : nullptr;
    if (!src || !src->GetMainImage()) return TJS_S_OK;
    tjs_int sx = static_cast<tjs_int>(*param[5]);
    tjs_int sy = static_cast<tjs_int>(*param[6]);
    tjs_int sw = static_cast<tjs_int>(*param[7]);
    tjs_int sh = static_cast<tjs_int>(*param[8]);
    tTVPRect dstRect(dx, dy, dx + dw, dy + dh);
    tTVPRect srcRect(sx, sy, sx + sw, sy + sh);
    dst->StretchCopy(dstRect, src->GetMainImage(), srcRect, stLinear, 0.0);
    return TJS_S_OK;
}

static tjs_error TJS_INTF_METHOD tjs_layer_save_image_ex(
    tTJSVariant *, tjs_int numparams, tTJSVariant **param, iTJSDispatch2 *objthis
) {
    tTJSNI_BaseLayer *layer = extract_layer(objthis);
    if (!layer || numparams < 1) return TJS_S_OK;
    ttstr filename(*param[0]);
    ttstr type = numparams >= 2 ? ttstr(*param[1]) : ttstr(TJS_W("png"));
    layer->SaveLayerImage(filename, type);
    return TJS_S_OK;
}

static void register_layerex_plugins() {
    attach_method_to_global_object(TJS_W("Layer"), TJS_W("drawTextEx"), tjs_layer_draw_text_ex);
    attach_method_to_global_object(TJS_W("Layer"), TJS_W("fillAlpha"), tjs_layer_fill_alpha);
    attach_method_to_global_object(TJS_W("Layer"), TJS_W("copyRightBlueToLeftAlpha"), tjs_layer_copy_right_blue_to_left_alpha);
    attach_method_to_global_object(TJS_W("Layer"), TJS_W("shrinkCopy"), tjs_layer_shrink_copy);
    attach_method_to_global_object(TJS_W("Layer"), TJS_W("saveLayerImage"), tjs_layer_save_image_ex);
}

static tjs_error TJS_INTF_METHOD tjs_system_add_font(
    tTJSVariant *result, tjs_int numparams, tTJSVariant **param, iTJSDispatch2 *
) {
    if (numparams < 1) return TJS_E_BADPARAMCOUNT;
    std::vector<tjs_string> faces;
    bool ok = TVPAddFontToFreeType(*param[0], &faces);
    if (result) {
        if (ok && !faces.empty()) {
            *result = tTJSVariant(faces[0].c_str());
        } else {
            *result = static_cast<tjs_int>(ok ? 1 : 0);
        }
    }
    return TJS_S_OK;
}

class DictKeysEnumerator : public tTJSDispatch {
public:
    iTJSDispatch2 *arr = nullptr;
    tjs_int idx = 0;

    tjs_error TJS_INTF_METHOD FuncCall(
        tjs_uint32, const tjs_char *, tjs_uint32 *,
        tTJSVariant *result, tjs_int numparams, tTJSVariant **param, iTJSDispatch2 *
    ) override {
        if (numparams >= 1 && arr) {
            arr->PropSetByNum(TJS_MEMBERENSURE, idx++, param[0], arr);
        }
        if (result) *result = static_cast<tjs_int>(1);
        return TJS_S_OK;
    }
};

static tjs_error TJS_INTF_METHOD tjs_scripts_get_object_keys(
    tTJSVariant *result, tjs_int numparams, tTJSVariant **param, iTJSDispatch2 *
) {
    if (numparams < 1) return TJS_E_BADPARAMCOUNT;
    iTJSDispatch2 *arr = TJSCreateArrayObject();
    if (param[0]->Type() == tvtObject && param[0]->AsObjectNoAddRef()) {
        DictKeysEnumerator enumCb;
        enumCb.arr = arr;
        tTJSVariantClosure closure(&enumCb, nullptr);
        param[0]->AsObjectNoAddRef()->EnumMembers(TJS_IGNOREPROP, &closure, param[0]->AsObjectNoAddRef());
    }
    if (result) *result = tTJSVariant(arr, arr);
    arr->Release();
    return TJS_S_OK;
}

static tjs_error TJS_INTF_METHOD tjs_scripts_get_object_count(
    tTJSVariant *result, tjs_int numparams, tTJSVariant **param, iTJSDispatch2 *
) {
    tjs_int count = 0;
    if (numparams >= 1 && param[0]->Type() == tvtObject && param[0]->AsObjectNoAddRef()) {
        param[0]->AsObjectNoAddRef()->GetCount(&count, nullptr, nullptr, param[0]->AsObjectNoAddRef());
    }
    if (result) *result = count;
    return TJS_S_OK;
}

static tjs_error TJS_INTF_METHOD tjs_json_parse(
    tTJSVariant *result, tjs_int numparams, tTJSVariant **param, iTJSDispatch2 *
) {
    if (numparams < 1) return TJS_E_BADPARAMCOUNT;
    ttstr src(*param[0]);
    tTJSVariant evaluated;
    try {
        TVPExecuteExpression(src, &evaluated);
    } catch (...) {
        evaluated = tTJSVariant();
    }
    if (result) *result = evaluated;
    return TJS_S_OK;
}

/* ========================================================================= */
/* 5. Native AlphaMovie Class (FFmpeg + Alpha Channel Compositing into Layer)*/
/* ========================================================================= */

class GalAlphaMovieNI : public tTJSNativeInstance {
public:
    gal_media_decoder_t *dec = nullptr;
    gal_media_info_t info{};
    tTJSNI_BaseLayer *targetLayer = nullptr;
    bool playing = false;
    bool loop = false;
    std::vector<uint8_t> rgbaFrame;

    void Clear() {
        playing = false;
        if (dec) {
            gal_media_close(&dec);
            dec = nullptr;
        }
        rgbaFrame.clear();
        memset(&info, 0, sizeof(info));
    }

    tjs_error TJS_INTF_METHOD Construct(tjs_int, tTJSVariant **, iTJSDispatch2 *) override {
        return TJS_S_OK;
    }

    void TJS_INTF_METHOD Invalidate() override {
        Clear();
    }
};

class GalAlphaMovieNC : public tTJSNativeClass {
public:
    static tjs_uint32 ClassID;

    GalAlphaMovieNC() : tTJSNativeClass(TJS_W("AlphaMovie")) {
        TJS_BEGIN_NATIVE_MEMBERS(AlphaMovie)
        TJS_DECL_EMPTY_FINALIZE_METHOD

        TJS_BEGIN_NATIVE_CONSTRUCTOR_DECL(_this, GalAlphaMovieNI, AlphaMovie) {
            (void)_this;
            return TJS_S_OK;
        }
        TJS_END_NATIVE_CONSTRUCTOR_DECL(AlphaMovie)

        TJS_BEGIN_NATIVE_METHOD_DECL(open) {
            TJS_GET_NATIVE_INSTANCE(_this, GalAlphaMovieNI);
            if (numparams < 1) return TJS_E_BADPARAMCOUNT;
            _this->Clear();
            std::string local = resolve_local_storage_path(TVPNormalizeStorageName(*param[0]));
            if (!local.empty() && gal_media_open(local.c_str(), &_this->dec) == GAL_OK && _this->dec) {
                gal_media_get_info(_this->dec, &_this->info);
                if (_this->info.width > 0 && _this->info.height > 0) {
                    _this->rgbaFrame.resize(static_cast<size_t>(_this->info.width) * static_cast<size_t>(_this->info.height) * 4u);
                }
            }
            if (result) *result = static_cast<tjs_int>(_this->dec != nullptr ? 1 : 0);
            return TJS_S_OK;
        }
        TJS_END_NATIVE_METHOD_DECL(open)

        TJS_BEGIN_NATIVE_METHOD_DECL(play) {
            TJS_GET_NATIVE_INSTANCE(_this, GalAlphaMovieNI);
            _this->playing = (_this->dec != nullptr);
            return TJS_S_OK;
        }
        TJS_END_NATIVE_METHOD_DECL(play)

        TJS_BEGIN_NATIVE_METHOD_DECL(stop) {
            TJS_GET_NATIVE_INSTANCE(_this, GalAlphaMovieNI);
            _this->playing = false;
            return TJS_S_OK;
        }
        TJS_END_NATIVE_METHOD_DECL(stop)

        TJS_BEGIN_NATIVE_METHOD_DECL(rewind) {
            TJS_GET_NATIVE_INSTANCE(_this, GalAlphaMovieNI);
            if (_this->dec) gal_media_seek(_this->dec, 0.0);
            return TJS_S_OK;
        }
        TJS_END_NATIVE_METHOD_DECL(rewind)

        TJS_BEGIN_NATIVE_METHOD_DECL(showNextImage) {
            TJS_GET_NATIVE_INSTANCE(_this, GalAlphaMovieNI);
            tTJSNI_BaseLayer *layer = _this->targetLayer;
            if (numparams >= 1 && param[0]->Type() == tvtObject) {
                layer = extract_layer(param[0]->AsObjectNoAddRef());
            }
            if (!_this->dec || !layer || _this->rgbaFrame.empty()) {
                if (result) *result = static_cast<tjs_int>(0);
                return TJS_S_OK;
            }
            double pts = 0.0;
            bool eof = false;
            if (gal_media_read_video_rgba(_this->dec, _this->rgbaFrame.data(), _this->rgbaFrame.size(), &pts, &eof) != GAL_OK) {
                if (result) *result = static_cast<tjs_int>(0);
                return TJS_S_OK;
            }
            if (eof) {
                if (_this->loop) {
                    gal_media_seek(_this->dec, 0.0);
                    gal_media_read_video_rgba(_this->dec, _this->rgbaFrame.data(), _this->rgbaFrame.size(), &pts, &eof);
                } else {
                    _this->playing = false;
                    if (result) *result = static_cast<tjs_int>(0);
                    return TJS_S_OK;
                }
            }
            // Top half RGB + Bottom half Alpha (standard AlphaMovie layout when aspect matches, otherwise RGBA)
            tjs_uint vw = _this->info.width;
            tjs_uint vh = _this->info.height;
            bool topBottomAlpha = (vh >= 2 && (vh % 2 == 0) && (vw * 9 > vh * 8));
            tjs_uint outH = topBottomAlpha ? (vh / 2) : vh;

            layer->IndependMainImage(false);
            if (layer->GetImageWidth() != vw || layer->GetImageHeight() != outH) {
                layer->SetImageSize(vw, outH);
            }
            if (layer->GetWidth() != vw || layer->GetHeight() != outH) {
                layer->SetSize(vw, outH);
            }
            tTVPBaseBitmap *bmp = layer->GetMainImage();
            if (bmp) {
                for (tjs_uint y = 0; y < outH; ++y) {
                    tjs_uint32 *dstRow = static_cast<tjs_uint32 *>(bmp->GetScanLineForWrite(y));
                    if (!dstRow) continue;
                    const uint8_t *rgbSrc = _this->rgbaFrame.data() + static_cast<size_t>(y) * vw * 4u;
                    const uint8_t *alphaSrc = topBottomAlpha
                        ? (_this->rgbaFrame.data() + static_cast<size_t>(y + outH) * vw * 4u)
                        : rgbSrc;
                    for (tjs_uint x = 0; x < vw; ++x) {
                        uint8_t r = rgbSrc[x * 4u + 0];
                        uint8_t g = rgbSrc[x * 4u + 1];
                        uint8_t b = rgbSrc[x * 4u + 2];
                        uint8_t a = topBottomAlpha ? alphaSrc[x * 4u + 0] : rgbSrc[x * 4u + 3];
                        dstRow[x] = (static_cast<tjs_uint32>(a) << 24) |
                                    (static_cast<tjs_uint32>(r) << 16) |
                                    (static_cast<tjs_uint32>(g) << 8) |
                                    static_cast<tjs_uint32>(b);
                    }
                }
                layer->Update();
            }
            if (result) *result = static_cast<tjs_int>(1);
            return TJS_S_OK;
        }
        TJS_END_NATIVE_METHOD_DECL(showNextImage)

        TJS_BEGIN_NATIVE_PROP_DECL(loop) {
            TJS_BEGIN_NATIVE_PROP_GETTER {
                TJS_GET_NATIVE_INSTANCE(_this, GalAlphaMovieNI);
                *result = static_cast<tjs_int>(_this->loop ? 1 : 0);
                return TJS_S_OK;
            }
            TJS_END_NATIVE_PROP_GETTER
            TJS_BEGIN_NATIVE_PROP_SETTER {
                TJS_GET_NATIVE_INSTANCE(_this, GalAlphaMovieNI);
                _this->loop = (static_cast<tjs_int>(*param) != 0);
                return TJS_S_OK;
            }
            TJS_END_NATIVE_PROP_SETTER
        }
        TJS_END_NATIVE_PROP_DECL(loop)

        TJS_BEGIN_NATIVE_PROP_DECL(screenWidth) {
            TJS_BEGIN_NATIVE_PROP_GETTER {
                TJS_GET_NATIVE_INSTANCE(_this, GalAlphaMovieNI);
                *result = static_cast<tjs_int>(_this->info.width);
                return TJS_S_OK;
            }
            TJS_END_NATIVE_PROP_GETTER
            TJS_DENY_NATIVE_PROP_SETTER
        }
        TJS_END_NATIVE_PROP_DECL(screenWidth)

        TJS_BEGIN_NATIVE_PROP_DECL(screenHeight) {
            TJS_BEGIN_NATIVE_PROP_GETTER {
                TJS_GET_NATIVE_INSTANCE(_this, GalAlphaMovieNI);
                *result = static_cast<tjs_int>(_this->info.height);
                return TJS_S_OK;
            }
            TJS_END_NATIVE_PROP_GETTER
            TJS_DENY_NATIVE_PROP_SETTER
        }
        TJS_END_NATIVE_PROP_DECL(screenHeight)

        TJS_END_NATIVE_MEMBERS
    }

protected:
    iTJSNativeInstance *CreateNativeInstance() override {
        return new GalAlphaMovieNI();
    }
};

tjs_uint32 GalAlphaMovieNC::ClassID = static_cast<tjs_uint32>(-1);

/* ========================================================================= */
/* 6. VideoOverlay FFmpeg Backend (Overlay + vomLayer Thread-Safe Dispatch)  */
/* ========================================================================= */

struct GalVideoSession {
    tTJSNI_VideoOverlay *owner = nullptr;
    tTVPVideoOverlayMode mode = vomOverlay;
    NativeEventQueueImplement *eventQueue = nullptr;
    gal_media_decoder_t *dec = nullptr;
    gal_media_info_t info{};
    std::string tempMediaPath;
    bool loop = false;
    bool visible = false;

    std::mutex mutex;
    std::vector<uint8_t> latestLayerRGBA;
    int32_t latestFrameIndex = 0;
    bool hasPendingLayerFrame = false;

    std::thread worker;
    std::atomic<bool> playing{false};
    std::atomic<bool> paused{false};
    std::atomic<bool> stopRequested{false};
    std::atomic<bool> audioRegistered{false};
};

static std::mutex g_videos_mutex;
static std::map<tTJSNI_VideoOverlay *, GalVideoSession *> g_videos;
static uint32_t g_video_seq = 0;

static uint32_t krkr_video_audio_pull(
    float *out_pcm, uint32_t frame_count, uint32_t, uint32_t, void *ud
) {
    auto *sess = static_cast<GalVideoSession *>(ud);
    if (!sess || !sess->dec || sess->stopRequested.load() || sess->paused.load()) {
        return 0;
    }
    uint32_t got = 0;
    bool eof = false;
    gal_media_read_audio_pcm(sess->dec, out_pcm, frame_count, &got, &eof);
    return got;
}

static void video_worker_loop(GalVideoSession *sess) {
    if (!sess || !sess->dec || sess->info.width == 0 || sess->info.height == 0) return;

    std::vector<uint8_t> frameBuf(static_cast<size_t>(sess->info.width) * static_cast<size_t>(sess->info.height) * 4u);
    const double frameSec = (sess->info.fps > 1.0 && sess->info.fps <= 120.0) ? (1.0 / sess->info.fps) : (1.0 / 30.0);

    if (sess->info.has_audio) {
        gal_sdl_host_set_audio_provider(krkr_video_audio_pull, sess);
        sess->audioRegistered = true;
    }

    while (!sess->stopRequested.load()) {
        if (!sess->playing.load() || sess->paused.load()) {
            std::this_thread::sleep_for(std::chrono::milliseconds(15));
            continue;
        }
        auto t0 = std::chrono::steady_clock::now();
        double pts = 0.0;
        bool eof = false;
        if (gal_media_read_video_rgba(sess->dec, frameBuf.data(), frameBuf.size(), &pts, &eof) != GAL_OK) {
            break;
        }
        if (eof) {
            if (sess->eventQueue && !sess->stopRequested.load()) {
                sess->eventQueue->PostEvent(NativeEvent(0x7002));
            }
            if (sess->loop && !sess->stopRequested.load()) {
                gal_media_seek(sess->dec, 0.0);
                sess->latestFrameIndex = 0;
                continue;
            }
            sess->playing = false;
            break;
        }

        ++sess->latestFrameIndex;
        if (sess->mode == vomLayer) {
            {
                std::lock_guard<std::mutex> lk(sess->mutex);
                sess->latestLayerRGBA = frameBuf;
                sess->hasPendingLayerFrame = true;
            }
            if (sess->eventQueue && !sess->stopRequested.load()) {
                sess->eventQueue->PostEvent(NativeEvent(0x7001));
            }
        } else {
            gal_sdl_host_submit_frame(
                frameBuf.data(),
                sess->info.width,
                sess->info.height,
                sess->info.width * 4u,
                GAL_PIXEL_FORMAT_RGBA8888
            );
        }

        double elapsed = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
        if (elapsed < frameSec && !sess->stopRequested.load()) {
            std::this_thread::sleep_for(std::chrono::duration<double>(frameSec - elapsed));
        }
    }

    if (sess->audioRegistered.exchange(false)) {
        gal_sdl_host_set_audio_provider(nullptr, nullptr);
    }
}

static void destroy_video_session(GalVideoSession *sess) {
    if (!sess) return;
    sess->stopRequested = true;
    sess->playing = false;
    if (sess->worker.joinable()) {
        sess->worker.join();
    }
    if (sess->audioRegistered.exchange(false)) {
        gal_sdl_host_set_audio_provider(nullptr, nullptr);
    }
    if (sess->dec) {
        gal_media_close(&sess->dec);
    }
    if (!sess->tempMediaPath.empty()) {
        unlink(sess->tempMediaPath.c_str());
        sess->tempMediaPath.clear();
    }
    delete sess;
}

} // namespace

/* ========================================================================= */
/* Public Helpers Called by gal_core_kirikiri.cpp & Patched krkrsdl2         */
/* ========================================================================= */

void gal_krkr_set_runtime_paths(
    const std::string &gameRoot,
    const std::string &saveDir,
    const std::string &cacheDir,
    gal_log_callback_t logCb,
    void *hostUserdata
) {
    std::lock_guard<std::mutex> lk(g_plugin_state_mutex);
    g_game_root = gameRoot;
    g_save_dir = saveDir;
    g_cache_dir = cacheDir;
    g_log_cb = logCb;
    g_host_userdata = hostUserdata;
}

void gal_krkr_configure_xp3_filter(
    const std::string &gameRoot,
    const std::string &saveDir,
    bool jitEnabled,
    uint32_t jitCacheLimitMB
) {
    std::lock_guard<std::mutex> lk(g_xp3_state.mutex);
    bool configured = false;

    const char *wasmCandidates[2] = { saveDir.c_str(), gameRoot.c_str() };
    for (int i = 0; i < 2; ++i) {
        if (!wasmCandidates[i] || wasmCandidates[i][0] == '\0') continue;
        std::string wasmPath = join_path(wasmCandidates[i], "xp3filter.wasm");
        if (!file_exists(wasmPath)) continue;

        std::vector<uint8_t> bytes = read_file_bytes(wasmPath, 16u * 1024u * 1024u);
        if (bytes.empty()) continue;

        if (!g_xp3_state.wasmRuntimeInit) {
            if (gal_wasm_init(jitEnabled, jitCacheLimitMB) == GAL_OK) {
                g_xp3_state.wasmRuntimeInit = true;
            }
        }
        if (g_xp3_state.wasmRuntimeInit) {
            char errBuf[256] = {0};
            gal_wasm_module_t *mod = nullptr;
            if (gal_wasm_load_module(bytes.data(), bytes.size(), &mod, errBuf, sizeof(errBuf)) == GAL_OK && mod) {
                static const char *kExports[] = { "xp3_decrypt", "decrypt", "filter" };
                for (int e = 0; e < 3; ++e) {
                    uint8_t dummy = 0;
                    if (gal_wasm_transform_buffer(mod, kExports[e], &dummy, 1, 0) != GAL_ERR_CORE_NOT_FOUND) {
                        g_xp3_state.wasmMod = mod;
                        g_xp3_state.wasmFuncName = kExports[e];
                        configured = true;
                        krkr_log(GAL_LOG_INFO, std::string("Loaded WAMR XP3 filter: ") + wasmPath + " fn=" + kExports[e]);
                        break;
                    }
                }
                if (!g_xp3_state.wasmMod) {
                    gal_wasm_unload_module(&mod);
                }
            } else {
                krkr_log(GAL_LOG_WARN, std::string("WAMR XP3 filter load failed: ") + errBuf);
            }
        }
        if (configured) break;
    }

    for (int i = 0; i < 2; ++i) {
        if (!wasmCandidates[i] || wasmCandidates[i][0] == '\0') continue;
        std::string jsonPath = join_path(wasmCandidates[i], "xp3filter.json");
        if (!file_exists(jsonPath)) continue;

        std::vector<uint8_t> jbytes = read_file_bytes(jsonPath, 64u * 1024u);
        if (jbytes.empty()) continue;
        std::string json(jbytes.begin(), jbytes.end());
        std::string modeStr;
        extract_json_string(json, "mode", modeStr);
        modeStr = ascii_lower(modeStr);

        if (modeStr == "xor") g_xp3_state.ruleMode = XP3_RULE_XOR_CONST;
        else if (modeStr == "hash_byte" || modeStr == "hash") g_xp3_state.ruleMode = XP3_RULE_HASH_BYTE_XOR;
        else if (modeStr == "add" || modeStr == "sub") g_xp3_state.ruleMode = XP3_RULE_SUB_CONST;

        extract_json_uint32(json, "key", g_xp3_state.key);
        extract_json_uint32(json, "offset_zero_key", g_xp3_state.offsetZeroKey);
        extract_json_uint32(json, "hash_shift", g_xp3_state.hashShift);

        if (g_xp3_state.ruleMode != XP3_RULE_NONE) {
            configured = true;
            krkr_log(GAL_LOG_INFO, std::string("Configured XP3 key rule (") + modeStr + ") from " + jsonPath);
            break;
        }
    }

    TVPSetXP3ArchiveExtractionFilter(configured ? gal_xp3_extraction_filter : nullptr);
}

void gal_krkr_update_xp3_jit(bool, uint32_t) {
    // WAMR Fast-JIT vs Interp mode is fixed at runtime init for safety under iOS TXM.
}

void gal_krkr_shutdown_xp3_filter(void) {
    TVPSetXP3ArchiveExtractionFilter(nullptr);
    std::lock_guard<std::mutex> lk(g_xp3_state.mutex);
    if (g_xp3_state.wasmMod) {
        gal_wasm_unload_module(&g_xp3_state.wasmMod);
        g_xp3_state.wasmMod = nullptr;
    }
    if (g_xp3_state.wasmRuntimeInit) {
        gal_wasm_shutdown();
        g_xp3_state.wasmRuntimeInit = false;
    }
    g_xp3_state.wasmFuncName.clear();
    g_xp3_state.ruleMode = XP3_RULE_NONE;
    g_xp3_state.key = 0;
    g_xp3_state.offsetZeroKey = 0;
    g_xp3_state.hashShift = 0;
}

void gal_krkr_register_wave_decoders(void) {
    if (!g_vorbis_creator) {
        g_vorbis_creator = new GalVorbisWaveDecoderCreator();
        TVPRegisterWaveDecoderCreator(g_vorbis_creator);
    }
    if (!g_ffmpeg_creator) {
        g_ffmpeg_creator = new GalFFmpegWaveDecoderCreator();
        TVPRegisterWaveDecoderCreator(g_ffmpeg_creator);
    }
}

void gal_krkr_unregister_wave_decoders(void) {
    if (g_vorbis_creator) {
        TVPUnregisterWaveDecoderCreator(g_vorbis_creator);
        delete g_vorbis_creator;
        g_vorbis_creator = nullptr;
    }
    if (g_ffmpeg_creator) {
        TVPUnregisterWaveDecoderCreator(g_ffmpeg_creator);
        delete g_ffmpeg_creator;
        g_ffmpeg_creator = nullptr;
    }
}

void gal_krkr_video_stop_all(void) {
    std::lock_guard<std::mutex> lk(g_videos_mutex);
    for (auto &kv : g_videos) {
        if (kv.second) {
            kv.second->stopRequested = true;
            kv.second->playing = false;
        }
    }
}

void gal_krkr_plugins_reset_all(void) {
    {
        std::lock_guard<std::mutex> lk(g_videos_mutex);
        for (auto &kv : g_videos) {
            destroy_video_session(kv.second);
        }
        g_videos.clear();
    }
    unregister_extrans_providers();
    gal_krkr_unregister_wave_decoders();
    gal_krkr_shutdown_xp3_filter();
    gal_win32_reset_krkr_plugins();
}

/* Hooks referenced by patched PluginImpl.cpp */
bool gal_krkr_try_load_builtin_plugin(const ttstr &name) {
    std::string raw = ascii_lower(to_utf8(name));
    size_t slash = raw.find_last_of("/\\");
    std::string base = (slash == std::string::npos) ? raw : raw.substr(slash + 1);
    for (const char *ext : { ".dll", ".tpm", ".so", ".dylib" }) {
        size_t elen = strlen(ext);
        if (base.size() > elen && base.compare(base.size() - elen, elen, ext) == 0) {
            base.erase(base.size() - elen);
            break;
        }
    }

    if (base == "wuvorbis" || base == "wuvorbis64" || base == "wuopus" || base == "wumsadp") {
        gal_krkr_register_wave_decoders();
        return true;
    }
    if (base == "fstat") {
        register_fstat_plugin();
        return true;
    }
    if (base == "extrans") {
        register_extrans_providers();
        return true;
    }
    if (base == "layerexdraw" || base == "layereximage" || base == "layerexbtoa" ||
        base == "layerexsave" || base == "shrinkcopy") {
        register_layerex_plugins();
        return true;
    }
    if (base == "addfont") {
        attach_method_to_global_object(TJS_W("System"), TJS_W("addFont"), tjs_system_add_font);
        return true;
    }
    if (base == "savestruct" || base == "scriptsex") {
        attach_method_to_global_object(TJS_W("Scripts"), TJS_W("getObjectKeys"), tjs_scripts_get_object_keys);
        attach_method_to_global_object(TJS_W("Scripts"), TJS_W("getObjectCount"), tjs_scripts_get_object_count);
        return true;
    }
    if (base == "json") {
        iTJSDispatch2 *jsonObj = TJSCreateDictionaryObject();
        tTJSNativeClassMethod *m = TJSCreateNativeClassMethod(tjs_json_parse);
        tTJSVariant mv(m);
        m->Release();
        jsonObj->PropSet(TJS_MEMBERENSURE | TJS_IGNOREPROP, TJS_W("parse"), nullptr, &mv, jsonObj);
        register_global_dispatch(TJS_W("JSON"), jsonObj);
        jsonObj->Release();
        return true;
    }
    if (base == "alphamovie" || base == "alphamov") {
        auto *cls = new GalAlphaMovieNC();
        register_global_dispatch(TJS_W("AlphaMovie"), cls);
        cls->Release();
        return true;
    }
    if (base == "windowex" || base == "win32dialog" || base == "krkrlive2d" || base == "krkrgles") {
        krkr_log(GAL_LOG_INFO, "Registered iOS compatibility shim for plugin: " + base);
        return true;
    }

    if (!g_game_root.empty()) {
        std::string utf8_name = to_utf8(name);
        for (char &ch : utf8_name) {
            if (ch == '\\') {
                ch = '/';
            }
        }
        std::vector<std::string> candidates;
        if (!utf8_name.empty()) {
            candidates.push_back(join_path(g_game_root, utf8_name));
        }
        candidates.push_back(join_path(g_game_root, base + ".dll"));
        candidates.push_back(join_path(join_path(g_game_root, "plugin"), base + ".dll"));
        candidates.push_back(join_path(join_path(g_game_root, "plugins"), base + ".dll"));
        for (const std::string &cand : candidates) {
            if (file_exists(cand)) {
                gal_win32_krkr_plugin_result_t bridge_res{};
                bool ok = gal_win32_try_load_krkr_plugin(
                    g_game_root.c_str(),
                    cand.c_str(),
                    base.c_str(),
                    &bridge_res
                );
                krkr_log(
                    ok ? GAL_LOG_INFO : GAL_LOG_WARN,
                    std::string("GalWin32Core .dll bridge (") + base + "): " +
                        (bridge_res.diagnostic[0] ? bridge_res.diagnostic : (ok ? "ok" : "failed"))
                );
                if (ok && bridge_res.v2link_succeeded) {
                    return true;
                }
                break;
            }
        }
    }
    return false;
}

void gal_krkr_log_plugin_warning(const ttstr &name, const char *detail) {
    std::string msg = std::string("[PluginFallback] ") + to_utf8(name) + " — " + (detail ? detail : "skipped");
    krkr_log(GAL_LOG_WARN, msg);
}

/* Hooks referenced by patched VideoOvlImpl.cpp */
void gal_krkr_video_close(tTJSNI_VideoOverlay *owner);

bool gal_krkr_video_open(
    tTJSNI_VideoOverlay *owner,
    const ttstr &name,
    tTVPVideoOverlayMode mode,
    tTJSNI_BaseLayer *,
    tTJSNI_BaseLayer *,
    bool loop,
    NativeEventQueueImplement *evq
) {
    gal_krkr_video_close(owner);

    std::string mediaPath;
    std::string tempPath;
    std::string localAttempt;
    try {
        localAttempt = resolve_local_storage_path(TVPNormalizeStorageName(name));
    } catch (...) {
        localAttempt.clear();
    }

    if (!localAttempt.empty() && file_exists(localAttempt)) {
        mediaPath = localAttempt;
    } else {
        tTJSBinaryStream *st = nullptr;
        try {
            st = TVPCreateStream(name, 0);
        } catch (...) {
            st = nullptr;
        }
        if (st) {
            std::string dir;
            {
                std::lock_guard<std::mutex> lk(g_plugin_state_mutex);
                dir = g_cache_dir.empty() ? "/tmp" : g_cache_dir;
            }
            tempPath = join_path(dir, "krkr_video_" + std::to_string(++g_video_seq) + ".bin");
            FILE *fp = fopen(tempPath.c_str(), "wb");
            if (fp) {
                uint8_t buf[32768];
                tjs_uint n = 0;
                while ((n = st->Read(buf, sizeof(buf))) > 0) {
                    fwrite(buf, 1, n, fp);
                }
                fclose(fp);
                mediaPath = tempPath;
            }
            delete st;
        }
    }

    if (mediaPath.empty()) return false;

    gal_media_decoder_t *dec = nullptr;
    if (gal_media_open(mediaPath.c_str(), &dec) != GAL_OK || !dec) {
        if (!tempPath.empty()) unlink(tempPath.c_str());
        return false;
    }

    auto *sess = new GalVideoSession();
    sess->owner = owner;
    sess->mode = mode;
    sess->eventQueue = evq;
    sess->dec = dec;
    sess->tempMediaPath = tempPath;
    sess->loop = loop;
    gal_media_get_info(dec, &sess->info);

    std::lock_guard<std::mutex> lk(g_videos_mutex);
    g_videos[owner] = sess;
    return true;
}

void gal_krkr_video_close(tTJSNI_VideoOverlay *owner) {
    GalVideoSession *sess = nullptr;
    {
        std::lock_guard<std::mutex> lk(g_videos_mutex);
        auto it = g_videos.find(owner);
        if (it != g_videos.end()) {
            sess = it->second;
            g_videos.erase(it);
        }
    }
    destroy_video_session(sess);
}

void gal_krkr_video_play(tTJSNI_VideoOverlay *owner) {
    std::lock_guard<std::mutex> lk(g_videos_mutex);
    auto it = g_videos.find(owner);
    if (it == g_videos.end() || !it->second) return;
    GalVideoSession *sess = it->second;
    sess->paused = false;
    if (sess->playing.load()) return;
    if (sess->worker.joinable()) {
        sess->stopRequested = true;
        sess->worker.join();
    }
    sess->stopRequested = false;
    sess->playing = true;
    sess->worker = std::thread(video_worker_loop, sess);
}

void gal_krkr_video_stop(tTJSNI_VideoOverlay *owner) {
    GalVideoSession *sess = nullptr;
    {
        std::lock_guard<std::mutex> lk(g_videos_mutex);
        auto it = g_videos.find(owner);
        if (it != g_videos.end()) sess = it->second;
    }
    if (!sess) return;
    sess->stopRequested = true;
    sess->playing = false;
    if (sess->worker.joinable()) {
        sess->worker.join();
    }
}

void gal_krkr_video_pause(tTJSNI_VideoOverlay *owner) {
    std::lock_guard<std::mutex> lk(g_videos_mutex);
    auto it = g_videos.find(owner);
    if (it != g_videos.end() && it->second) {
        it->second->paused = true;
    }
}

void gal_krkr_video_rewind(tTJSNI_VideoOverlay *owner) {
    std::lock_guard<std::mutex> lk(g_videos_mutex);
    auto it = g_videos.find(owner);
    if (it != g_videos.end() && it->second && it->second->dec) {
        gal_media_seek(it->second->dec, 0.0);
        it->second->latestFrameIndex = 0;
    }
}

void gal_krkr_video_set_visible(tTJSNI_VideoOverlay *owner, bool visible) {
    std::lock_guard<std::mutex> lk(g_videos_mutex);
    auto it = g_videos.find(owner);
    if (it != g_videos.end() && it->second) {
        it->second->visible = visible;
    }
}

void gal_krkr_video_get_size(tTJSNI_VideoOverlay *owner, tjs_int *w, tjs_int *h) {
    std::lock_guard<std::mutex> lk(g_videos_mutex);
    auto it = g_videos.find(owner);
    if (it != g_videos.end() && it->second) {
        if (w) *w = static_cast<tjs_int>(it->second->info.width);
        if (h) *h = static_cast<tjs_int>(it->second->info.height);
    } else {
        if (w) *w = 0;
        if (h) *h = 0;
    }
}

bool gal_krkr_video_pop_layer_frame(
    tTJSNI_VideoOverlay *owner,
    tTJSNI_BaseLayer *layer1,
    tTJSNI_BaseLayer *layer2,
    tjs_int *out_frame
) {
    GalVideoSession *sess = nullptr;
    {
        std::lock_guard<std::mutex> lk(g_videos_mutex);
        auto it = g_videos.find(owner);
        if (it != g_videos.end()) sess = it->second;
    }
    if (!sess) return false;

    std::vector<uint8_t> rgba;
    tjs_uint vw = 0;
    tjs_uint vh = 0;
    tjs_int frameNo = 0;
    {
        std::lock_guard<std::mutex> lk(sess->mutex);
        if (!sess->hasPendingLayerFrame || sess->latestLayerRGBA.empty()) return false;
        rgba.swap(sess->latestLayerRGBA);
        sess->hasPendingLayerFrame = false;
        vw = sess->info.width;
        vh = sess->info.height;
        frameNo = sess->latestFrameIndex;
    }

    auto blitToLayer = [&](tTJSNI_BaseLayer *layer) {
        if (!layer || vw == 0 || vh == 0) return;
        layer->IndependMainImage(false);
        if (layer->GetImageWidth() != vw || layer->GetImageHeight() != vh) {
            layer->SetImageSize(vw, vh);
        }
        if (layer->GetWidth() != vw || layer->GetHeight() != vh) {
            layer->SetSize(vw, vh);
        }
        tTVPBaseBitmap *bmp = layer->GetMainImage();
        if (!bmp) return;
        for (tjs_uint y = 0; y < vh; ++y) {
            tjs_uint32 *dst = static_cast<tjs_uint32 *>(bmp->GetScanLineForWrite(y));
            if (!dst) continue;
            const uint8_t *src = rgba.data() + static_cast<size_t>(y) * vw * 4u;
            for (tjs_uint x = 0; x < vw; ++x) {
                dst[x] = (static_cast<tjs_uint32>(src[x * 4u + 3]) << 24) |
                         (static_cast<tjs_uint32>(src[x * 4u + 0]) << 16) |
                         (static_cast<tjs_uint32>(src[x * 4u + 1]) << 8) |
                         static_cast<tjs_uint32>(src[x * 4u + 2]);
            }
        }
        layer->Update();
    };

    blitToLayer(layer1);
    blitToLayer(layer2);
    if (out_frame) *out_frame = frameNo;
    return true;
}

tjs_int64 gal_krkr_video_get_total_time(tTJSNI_VideoOverlay *owner) {
    std::lock_guard<std::mutex> lk(g_videos_mutex);
    auto it = g_videos.find(owner);
    if (it != g_videos.end() && it->second) {
        return static_cast<tjs_int64>(it->second->info.duration_sec * 1000.0);
    }
    return 0;
}

tjs_real gal_krkr_video_get_fps(tTJSNI_VideoOverlay *owner) {
    std::lock_guard<std::mutex> lk(g_videos_mutex);
    auto it = g_videos.find(owner);
    if (it != g_videos.end() && it->second) {
        return it->second->info.fps;
    }
    return 0.0;
}

tjs_int gal_krkr_video_get_frame_count(tTJSNI_VideoOverlay *owner) {
    std::lock_guard<std::mutex> lk(g_videos_mutex);
    auto it = g_videos.find(owner);
    if (it != g_videos.end() && it->second) {
        return static_cast<tjs_int>(it->second->info.duration_sec * it->second->info.fps);
    }
    return 0;
}

tjs_int gal_krkr_video_get_current_frame(tTJSNI_VideoOverlay *owner) {
    std::lock_guard<std::mutex> lk(g_videos_mutex);
    auto it = g_videos.find(owner);
    return (it != g_videos.end() && it->second) ? it->second->latestFrameIndex : 0;
}

void gal_krkr_video_set_time_pos(tTJSNI_VideoOverlay *owner, tjs_uint64 ms) {
    std::lock_guard<std::mutex> lk(g_videos_mutex);
    auto it = g_videos.find(owner);
    if (it != g_videos.end() && it->second && it->second->dec) {
        gal_media_seek(it->second->dec, static_cast<double>(ms) / 1000.0);
    }
}

tjs_uint64 gal_krkr_video_get_time_pos(tTJSNI_VideoOverlay *owner) {
    std::lock_guard<std::mutex> lk(g_videos_mutex);
    auto it = g_videos.find(owner);
    if (it != g_videos.end() && it->second && it->second->info.fps > 0.0) {
        return static_cast<tjs_uint64>((static_cast<double>(it->second->latestFrameIndex) / it->second->info.fps) * 1000.0);
    }
    return 0;
}
