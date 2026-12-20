// 隨口：用 ws/soundcore（另一組人獨立寫的錄音豆程式庫，0BSD）附的測試資料，交叉檢查 OpenBeanKit 的加解密。
// 沒有實機也能確認：握手推出的金鑰、檔案金鑰、每一片音訊的解密都算對。資料在 Vectors/（來源 ws/soundcore commit b551769）

import AVFoundation
import CryptoKit
@testable import OpenBeanKit
import XCTest

final class CrossCheckTests: XCTestCase {
    private func vectors(_ name: String) throws -> [String: Any] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Vectors/\(name)", withExtension: "json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func hex(_ object: Any?) throws -> [UInt8] {
        let text = try XCTUnwrap(object as? String)
        var out: [UInt8] = []
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            out.append(try XCTUnwrap(UInt8(text[index..<next], radix: 16)))
            index = next
        }
        return out
    }

    func testAESCTRMatchesNIST() throws {
        let v = try XCTUnwrap(vectors("crypto")["aes_256_ctr"] as? [String: Any])
        let out = try AESCTR.apply(key: hex(v["key_hex"]), iv: hex(v["iv_hex"]), data: hex(v["plaintext_hex"]))
        XCTAssertEqual(out, try hex(v["ciphertext_hex"]))
    }

    func testHKDFMatches() throws {
        let v = try XCTUnwrap(vectors("crypto")["hkdf_sha256"] as? [String: Any])
        let key = SessionCrypto.hkdf(try hex(v["shared_secret_hex"]), salt: try hex(v["salt_hex"]), info: try hex(v["info_hex"]), length: 32)
        XCTAssertEqual(key, try hex(v["derived_key_hex"]))
    }

    /// ECDH：私鑰 3 和 4 算出來的共同祕密要一樣（CryptoKit 的 X 座標）
    func testECDHSharedSecretMatches() throws {
        let v = try XCTUnwrap(vectors("crypto")["ecdh_p256"] as? [String: Any])
        func privateKey(_ value: [UInt8]) throws -> P256.KeyAgreement.PrivateKey {
            try P256.KeyAgreement.PrivateKey(rawRepresentation: [UInt8](repeating: 0, count: 32 - value.count) + value)
        }
        let app = try privateKey(hex(v["app_private_value_hex"]))
        XCTAssertEqual(Array(app.publicKey.x963Representation), try hex(v["app_public_key_hex"]))
        let device = try P256.KeyAgreement.PublicKey(x963Representation: hex(v["device_public_key_hex"]))
        let shared = try app.sharedSecretFromKeyAgreement(with: device).withUnsafeBytes { Array($0) }
        XCTAssertEqual(shared, try hex(v["shared_secret_hex"]))
    }

    /// 檔案金鑰（用工作階段金鑰解開檔頭）＋第 3 片音訊的解密
    func testFileKeyAndAudioSliceMatch() throws {
        let all = try vectors("crypto")
        let fk = try XCTUnwrap(all["file_key"] as? [String: Any])
        let plain = try AESCTR.apply(key: hex(fk["session_key_hex"]), iv: hex(fk["session_nonce_hex"]), data: hex(fk["encrypted_file_key_hex"]))
        XCTAssertEqual(String(decoding: plain.prefix(14), as: UTF8.self), "soundcored3200")
        let fileKey = Array(plain[14..<46])
        XCTAssertEqual(fileKey, try hex(fk["file_key_hex"]))

        let counter = try XCTUnwrap(all["audio_counter"] as? [String: Any])
        let slice = try XCTUnwrap(all["audio_slice"] as? [String: Any])
        let decryptor = FileDecryptor(key: fileKey, nonce: try hex(counter["nonce_hex"]))
        let seq = try XCTUnwrap(slice["sequence"] as? Int)
        XCTAssertEqual(try decryptor.decrypt(seq: UInt32(seq), data: hex(slice["ciphertext_hex"])), try hex(slice["plaintext_hex"]))
    }

    /// Opus 解碼（系統內建的解碼器）：先用系統的 Opus 編碼器把一段 440 Hz 的聲音編成一個 20 ms 的封包，再解回來要有聲音
    func testOpusDecoderDecodesRealPacket() throws {
        var asbd = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatOpus, mFormatFlags: 0,
                                               mBytesPerPacket: 0, mFramesPerPacket: 960, mBytesPerFrame: 0,
                                               mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
        let opus = try XCTUnwrap(AVAudioFormat(streamDescription: &asbd))
        let pcmFormat = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 1, interleaved: false))
        let encoder = try XCTUnwrap(AVAudioConverter(from: pcmFormat, to: opus))
        let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: 960 * 5))
        input.frameLength = 960 * 5
        for i in 0..<Int(input.frameLength) { input.floatChannelData![0][i] = 0.3 * sin(2 * .pi * 440 * Float(i) / 48000) }
        let packets = AVAudioCompressedBuffer(format: opus, packetCapacity: 8, maximumPacketSize: encoder.maximumOutputPacketSize)
        var fed = false
        var error: NSError?
        encoder.convert(to: packets, error: &error) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return input
        }
        XCTAssertNil(error)
        XCTAssertGreaterThan(packets.packetCount, 1)
        let descriptions = try XCTUnwrap(packets.packetDescriptions)

        let decoder = try OpusDecoder()
        var peak: Float = 0
        var decodedFrames = 0
        for p in 0..<Int(packets.packetCount) {
            let d = descriptions[p]
            let bytes = Array(UnsafeRawBufferPointer(start: packets.data + Int(d.mStartOffset), count: Int(d.mDataByteSize)))
            let pcm = try decoder.decode(bytes)
            decodedFrames += Int(pcm.frameLength)
            for i in 0..<Int(pcm.frameLength) { peak = max(peak, abs(pcm.floatChannelData![0][i])) }
        }
        XCTAssertGreaterThan(decodedFrames, 0)
        XCTAssertGreaterThan(peak, 0.05, "解出來應該有聲音")
    }
}
