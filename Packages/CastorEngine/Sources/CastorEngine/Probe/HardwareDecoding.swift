import VideoToolbox

/// What this Mac's video hardware can decode.
public enum HardwareDecoding {
    /// AV1 decoding in hardware arrived with the M3. Without it ffmpeg's own
    /// AV1 decoder cannot work at all, and dav1d decodes on the CPU instead.
    public static let supportsAV1 = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
}
