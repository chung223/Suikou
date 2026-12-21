using System.Text;

namespace Shiyin.Suikou;

/// <summary>
/// 讀 ONNX 模型檔裡的標記（metadata_props），不載入模型。
/// 一定要在載入前看：sherpa-onnx 碰到別種模型（標記缺一個）會直接結束整個程序，不是丟例外，攔不住（2026-12-22 實測，拿 VAD 的模型檔試）。
/// ONNX 是 protobuf 的 ModelProto，最外層一個欄位接一個欄位；標記是第 14 欄，其他的照長度跳過，兩百多 MB 的檔也只讀幾 KB
/// </summary>
public static class OnnxMetadata
{
    const int MetadataField = 14, MaxEntry = 1 << 20;

    /// <summary>讀不出來（不是 ONNX、檔案被截斷）丟 InvalidDataException</summary>
    public static Dictionary<string, string> Read(string file)
    {
        using var stream = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.Read);
        var result = new Dictionary<string, string>();
        while (stream.Position < stream.Length)
        {
            var tag = Varint(stream);
            if ((tag & 7) == 0)
            {
                Varint(stream);   // 數字欄位：讀掉就好
                continue;
            }
            var length = (tag & 7) switch
            {
                1 => 8,
                2 => (long)Math.Min(Varint(stream), long.MaxValue),
                5 => 4,
                _ => throw new InvalidDataException("wire type"),
            };
            if (length > stream.Length - stream.Position) throw new InvalidDataException("truncated");
            if (tag >> 3 != MetadataField || (tag & 7) != 2)
            {
                stream.Seek(length, SeekOrigin.Current);
                continue;
            }
            if (length > MaxEntry) throw new InvalidDataException("metadata too long");
            var entry = new byte[length];
            stream.ReadExactly(entry);
            var (key, value) = Entry(entry);
            result[key] = value;
        }
        return result;
    }

    /// <summary>StringStringEntryProto：1 是鍵、2 是值</summary>
    static (string Key, string Value) Entry(byte[] bytes)
    {
        string key = "", value = "";
        using var stream = new MemoryStream(bytes);
        while (stream.Position < stream.Length)
        {
            var tag = Varint(stream);
            var length = Varint(stream);
            if ((tag & 7) != 2 || length > (ulong)(stream.Length - stream.Position)) throw new InvalidDataException("metadata entry");
            var text = Encoding.UTF8.GetString(bytes, (int)stream.Position, (int)length);
            stream.Seek((long)length, SeekOrigin.Current);
            if (tag >> 3 == 1) key = text;
            else if (tag >> 3 == 2) value = text;
        }
        return (key, value);
    }

    static ulong Varint(Stream stream)
    {
        ulong value = 0;
        for (var shift = 0; shift < 64; shift += 7)
        {
            var b = stream.ReadByte();
            if (b < 0) throw new InvalidDataException("truncated");
            value |= (ulong)(b & 0x7F) << shift;
            if (b < 0x80) return value;
        }
        throw new InvalidDataException("varint");
    }
}
