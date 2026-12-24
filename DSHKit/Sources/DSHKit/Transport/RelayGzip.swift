import Foundation
import zlib

/// Streaming gzip inflate/deflate helpers for E2EE relay HTTP payloads (`body_enc: "gzip"`).
/// Enforces a hard output byte cap to prevent zip-bomb OOM attacks.
public enum DSHRelayGzip {
    public static let defaultMaxOutputBytes = 32 * 1024 * 1024 // 32 MiB

    /// Inflates a gzip-encoded payload (`16 + MAX_WBITS`) with streaming output cap.
    /// Throws `DSHError.invalidPayload` on corrupt/truncated gzip data or when decompressed output exceeds `maxOutputBytes`.
    public static func decompress(_ input: Data, maxOutputBytes: Int = defaultMaxOutputBytes) throws -> Data {
        guard !input.isEmpty, input.count <= Int(UInt32.max), maxOutputBytes > 0 else {
            throw DSHError.invalidPayload
        }

        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            MAX_WBITS + 16,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else { throw DSHError.invalidPayload }
        defer { inflateEnd(&stream) }

        let chunkSize = 64 * 1024
        var outBuffer = [UInt8](repeating: 0, count: chunkSize)
        var output = Data()

        let result: Int32 = input.withUnsafeBytes { rawInput -> Int32 in
            guard let baseAddress = rawInput.bindMemory(to: Bytef.self).baseAddress else {
                return Z_DATA_ERROR
            }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: baseAddress)
            stream.avail_in = uInt(input.count)

            var status: Int32 = Z_OK
            while status == Z_OK {
                let produced = outBuffer.withUnsafeMutableBytes { rawOut -> Int in
                    guard let outPtr = rawOut.bindMemory(to: Bytef.self).baseAddress else { return -1 }
                    stream.next_out = outPtr
                    stream.avail_out = uInt(chunkSize)
                    status = inflate(&stream, Z_NO_FLUSH)
                    return chunkSize - Int(stream.avail_out)
                }
                if produced < 0 { return Z_MEM_ERROR }
                if produced > 0 {
                    if output.count + produced > maxOutputBytes {
                        return Z_BUF_ERROR
                    }
                    output.append(contentsOf: outBuffer[0..<produced])
                }
                if status == Z_STREAM_END {
                    return Z_STREAM_END
                }
                if status == Z_BUF_ERROR && stream.avail_in == 0 {
                    return Z_DATA_ERROR
                }
            }
            return status
        }

        guard result == Z_STREAM_END else {
            throw DSHError.invalidPayload
        }
        return output
    }

    /// Deflates `input` into standard gzip format (`16 + MAX_WBITS`).
    public static func compress(_ input: Data, level: Int32 = Z_DEFAULT_COMPRESSION) throws -> Data {
        guard input.count <= Int(UInt32.max) else { throw DSHError.invalidPayload }
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            level,
            Z_DEFLATED,
            MAX_WBITS + 16,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else { throw DSHError.invalidPayload }
        defer { deflateEnd(&stream) }

        let chunkSize = 64 * 1024
        var outBuffer = [UInt8](repeating: 0, count: chunkSize)
        var output = Data()

        let status: Int32 = input.withUnsafeBytes { rawInput -> Int32 in
            if !input.isEmpty, let baseAddress = rawInput.bindMemory(to: Bytef.self).baseAddress {
                stream.next_in = UnsafeMutablePointer<Bytef>(mutating: baseAddress)
                stream.avail_in = uInt(input.count)
            } else {
                stream.next_in = nil
                stream.avail_in = 0
            }
            var ret: Int32 = Z_OK
            while ret == Z_OK {
                let produced = outBuffer.withUnsafeMutableBytes { rawOut -> Int in
                    guard let outPtr = rawOut.bindMemory(to: Bytef.self).baseAddress else { return -1 }
                    stream.next_out = outPtr
                    stream.avail_out = uInt(chunkSize)
                    ret = deflate(&stream, Z_FINISH)
                    return chunkSize - Int(stream.avail_out)
                }
                if produced < 0 { return Z_MEM_ERROR }
                if produced > 0 {
                    output.append(contentsOf: outBuffer[0..<produced])
                }
            }
            return ret
        }

        guard status == Z_STREAM_END else { throw DSHError.invalidPayload }
        return output
    }
}
