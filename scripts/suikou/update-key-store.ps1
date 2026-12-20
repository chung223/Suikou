# 隨口 Windows 版的更新金鑰私鑰：存在這台電腦的 Windows 認證管理員（一般認證，目標名稱 men.chung.suikou.update-key），不進 repo
#   . scripts/suikou/update-key-store.ps1     載入下面兩個函式
#   Save-SuikouUpdateKey <私鑰.pem>           存進認證管理員（存好後請刪掉 pem 檔，另外備份到安全的地方）
#   Get-SuikouUpdateKey                        讀出私鑰的 PEM（pack-windows.ps1 簽更新說明時用，只放在那次執行的環境變數）
# 公鑰在 windows/src/Shiyin.Core/Suikou/Brand.cs 的 UpdatePublicKey；換金鑰時兩邊一起換，舊版的 app 就收不到之後的更新
$SuikouUpdateKeyTarget = 'men.chung.suikou.update-key'

if (-not ('SuikouCredential' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class SuikouCredential
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct Credential
    {
        public int Flags;
        public int Type;
        public string TargetName;
        public string Comment;
        public long LastWritten;
        public int CredentialBlobSize;
        public IntPtr CredentialBlob;
        public int Persist;
        public int AttributeCount;
        public IntPtr Attributes;
        public string TargetAlias;
        public string UserName;
    }

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CredWrite(ref Credential credential, int flags);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CredRead(string target, int type, int flags, out IntPtr credential);
    [DllImport("advapi32.dll")]
    static extern void CredFree(IntPtr buffer);

    const int Generic = 1, PersistLocalMachine = 2;

    public static void Write(string target, string user, string secret)
    {
        var bytes = Encoding.UTF8.GetBytes(secret);
        var blob = Marshal.AllocHGlobal(bytes.Length);
        try
        {
            Marshal.Copy(bytes, 0, blob, bytes.Length);
            var credential = new Credential { Type = Generic, TargetName = target, UserName = user, CredentialBlob = blob, CredentialBlobSize = bytes.Length, Persist = PersistLocalMachine };
            if (!CredWrite(ref credential, 0)) throw new InvalidOperationException("CredWrite failed: " + Marshal.GetLastWin32Error());
        }
        finally { Marshal.FreeHGlobal(blob); }
    }

    public static string Read(string target)
    {
        IntPtr pointer;
        if (!CredRead(target, Generic, 0, out pointer)) return null;
        try
        {
            var credential = (Credential)Marshal.PtrToStructure(pointer, typeof(Credential));
            var bytes = new byte[credential.CredentialBlobSize];
            Marshal.Copy(credential.CredentialBlob, bytes, 0, bytes.Length);
            return Encoding.UTF8.GetString(bytes);
        }
        finally { CredFree(pointer); }
    }
}
'@
}

function Save-SuikouUpdateKey([string]$Path) {
    $pem = [System.IO.File]::ReadAllText((Resolve-Path $Path))
    if ($pem -notmatch 'BEGIN (EC )?PRIVATE KEY') { throw "$Path 不是私鑰的 PEM" }
    if ([SuikouCredential]::Read($SuikouUpdateKeyTarget)) { throw "認證管理員裡已經有 $SuikouUpdateKeyTarget，不覆蓋（要換金鑰請先手動刪掉）" }
    [SuikouCredential]::Write($SuikouUpdateKeyTarget, 'suikou', $pem)
    if ([SuikouCredential]::Read($SuikouUpdateKeyTarget) -ne $pem) { throw '存進去後讀出來不一樣' }
    "已存進認證管理員：$SuikouUpdateKeyTarget"
}

function Get-SuikouUpdateKey {
    $pem = [SuikouCredential]::Read($SuikouUpdateKeyTarget)
    if (-not $pem) { throw "認證管理員裡沒有 $SuikouUpdateKeyTarget（這台不是發版用的電腦，或金鑰還沒建）" }
    $pem
}
