# Optional experiment. Loading this file defines functions only.
function Initialize-VenixReliefType {
    if ('Venix.ReliefTarget' -as [type]) { return }
    Add-Type -Language CSharp -ErrorAction Stop -TypeDefinition @'
using System;
using System.IO;
using System.Text;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

[assembly: DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
namespace Venix {
    // A target stays bound to one process handle even if its PID gets reused.
    public sealed class ReliefTarget : IDisposable {
        sealed class Handle : SafeHandleZeroOrMinusOneIsInvalid {
            public Handle() : base(true) {}
            protected override bool ReleaseHandle() { return CloseHandle(handle); }
        }
        [StructLayout(LayoutKind.Sequential)]
        struct Counters {
            public uint Size, Faults;
            public UIntPtr Peak, WorkingSet, PeakPool, Pool, PeakNonPaged, NonPaged, Pagefile, PeakPagefile;
        }
        [StructLayout(LayoutKind.Sequential)]
        struct TrustFile {
            public uint Size;
            public IntPtr Path, File, Subject;
        }
        [StructLayout(LayoutKind.Sequential)]
        struct TrustData {
            public uint Size;
            public IntPtr Policy, Client;
            public uint UI, Revocation, Choice;
            public IntPtr File;
            public uint StateAction;
            public IntPtr State, URL;
            public uint Flags, Context;
            public IntPtr Settings;
        }

        [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
        [DllImport("kernel32.dll")] static extern Handle OpenProcess(uint rights, bool inherit, int pid);
        [DllImport("kernel32.dll")] static extern int GetCurrentProcessId();
        [DllImport("kernel32.dll")] static extern int GetProcessId(Handle process);
        [DllImport("kernel32.dll")] static extern bool GetProcessTimes(Handle process,
            out long created, out long exited, out long kernel, out long user);
        [DllImport("kernel32.dll")] static extern bool GetExitCodeProcess(Handle process, out uint code);
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, ExactSpelling=true)]
        static extern bool QueryFullProcessImageNameW(Handle process, uint flags, StringBuilder path, ref uint size);
        [DllImport("advapi32.dll")] static extern bool OpenProcessToken(Handle process, uint access, out Handle token);
        [DllImport("advapi32.dll")] static extern bool GetTokenInformation(Handle token, int kind,
            IntPtr dest, int count, out int length);
        [DllImport("advapi32.dll")] static extern bool EqualSid(IntPtr first, IntPtr second);
        [DllImport("psapi.dll")] static extern bool GetProcessMemoryInfo(Handle process, ref Counters info, uint size);
        [DllImport("psapi.dll")] static extern bool EmptyWorkingSet(Handle process);
        [DllImport("wintrust.dll", ExactSpelling=true)]
        static extern int WinVerifyTrust(IntPtr window, ref Guid action, ref TrustData data);
        [DllImport("wintrust.dll")] static extern IntPtr WTHelperProvDataFromStateData(IntPtr state);
        [DllImport("wintrust.dll")] static extern IntPtr WTHelperGetProvSignerFromChain(
            IntPtr data, uint index, bool countersigner, uint counterIndex);
        [DllImport("wintrust.dll")] static extern IntPtr WTHelperGetProvCertFromChain(IntPtr signer, uint index);
        [DllImport("crypt32.dll", CharSet=CharSet.Unicode, ExactSpelling=true)]
        static extern uint CertGetNameStringW(IntPtr cert, uint kind, uint flags, IntPtr parameter,
            StringBuilder name, uint length);

        const uint Query = 0x1000, SetQuota = 0x0100, TokenQuery = 8;
        const int TokenUser = 1, TokenSessionId = 12, TokenElevation = 20;
        readonly Handle process;
        readonly int id;
        readonly long creation;
        readonly string image;
        static int attempted;
        public DateTime StartedUtc { get { return DateTime.FromFileTimeUtc(creation); } }
        public int Session { get; private set; }
        public static bool Attempted { get { return System.Threading.Interlocked.CompareExchange(ref attempted, 0, 0) != 0; } }

        static void Require(bool condition) {
            if (!condition) throw new InvalidOperationException("Relief safety check failed.");
        }
        static void Interactive() {
            Require(Environment.OSVersion.Platform == PlatformID.Win32NT && Environment.UserInteractive &&
                !Console.IsInputRedirected && !Console.IsOutputRedirected);
        }
        static Handle Token(Handle h) {
            Handle token;
            Require(OpenProcessToken(h, TokenQuery, out token) && !token.IsInvalid);
            return token;
        }
        static int TokenNumber(Handle token, int kind, IntPtr buffer) {
            int size;
            Require(GetTokenInformation(token, kind, buffer, 4, out size) && size == 4);
            return Marshal.ReadInt32(buffer);
        }
        static IntPtr UserSid(Handle token, IntPtr buffer) {
            // TOKEN_USER begins with a SID pointer into the returned buffer.
            int length;
            Require(GetTokenInformation(token, TokenUser, buffer, 512, out length) && length >= IntPtr.Size);
            IntPtr sid = Marshal.ReadIntPtr(buffer);
            Require(sid != IntPtr.Zero);
            return sid;
        }
        public static bool SameUserSession(bool sameOwner, int mine, int theirs, int myElevation, int theirElevation) {
            return sameOwner && mine > 0 && mine == theirs && myElevation == 0 && theirElevation == 0;
        }
        int CheckOwner() {
            using (Handle self = OpenProcess(Query, false, GetCurrentProcessId()))
            using (Handle mine = Token(self))
            using (Handle theirs = Token(process)) {
                IntPtr block = Marshal.AllocHGlobal(1024);
                try {
                    int session = TokenNumber(mine, TokenSessionId, block);
                    int other = TokenNumber(theirs, TokenSessionId, block);
                    int myElevation = TokenNumber(mine, TokenElevation, block);
                    int theirElevation = TokenNumber(theirs, TokenElevation, block);
                    bool same = EqualSid(UserSid(mine, block), UserSid(theirs, IntPtr.Add(block, 512)));
                    Require(SameUserSession(same, session, other, myElevation, theirElevation));
                    return session;
                } finally { Marshal.FreeHGlobal(block); }
            }
        }
        long StartTime() {
            long created, exited, kernel, user;
            uint code;
            Require(GetProcessId(process) == id);
            Require(GetExitCodeProcess(process, out code) && code == 259);
            Require(GetProcessTimes(process, out created, out exited, out kernel, out user));
            Require(created > 0); // Exit FILETIME is undefined while a process is live.
            return created;
        }
        string ImageName() {
            StringBuilder name = new StringBuilder(32768);
            uint size = (uint)name.Capacity;
            Require(QueryFullProcessImageNameW(process, 0, name, ref size) && size > 0);
            return name.ToString();
        }
        public static bool StandardPath(string imagePath, string root) {
            // Accept only a local, versioned desktop installation. No arbitrary launcher paths.
            if (String.IsNullOrEmpty(root) || root.Length < 3 || root[1] != ':' || root[2] != '\\' ||
                String.IsNullOrEmpty(imagePath)) return false;
            string prefix = root.TrimEnd('\\') + @"\Roblox\Versions\version-";
            const string suffix = @"\RobloxPlayerBeta.exe";
            if (!imagePath.StartsWith(prefix, StringComparison.OrdinalIgnoreCase) ||
                !imagePath.EndsWith(suffix, StringComparison.OrdinalIgnoreCase) ||
                imagePath.Length != prefix.Length + 16 + suffix.Length) return false;
            for (int n = prefix.Length; n < prefix.Length + 16; n++) {
                char c = imagePath[n];
                if (!(c >= '0' && c <= '9' || c >= 'a' && c <= 'f' || c >= 'A' && c <= 'F')) return false;
            }
            return true;
        }
        static void CheckSignature(string path) {
            // Check Authenticode offline. Read the signer used by WinVerifyTrust, not an unrelated certificate.
            Guid action = new Guid("00AAC56B-CD44-11D0-8CC2-00C04FC295EE");
            TrustFile file = new TrustFile();
            TrustData data = new TrustData();
            file.Size = (uint)Marshal.SizeOf(typeof(TrustFile));
            data.Size = (uint)Marshal.SizeOf(typeof(TrustData));
            data.UI = 2;            // WTD_UI_NONE
            data.Choice = 1;        // WTD_CHOICE_FILE
            data.Flags = 0x1000;    // WTD_CACHE_ONLY_URL_RETRIEVAL
            data.StateAction = 1;   // WTD_STATEACTION_VERIFY
            using (FileStream input = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.Read)) {
                try {
                    file.File = input.SafeFileHandle.DangerousGetHandle();
                    file.Path = Marshal.StringToHGlobalUni(path);
                    data.File = Marshal.AllocHGlobal((int)file.Size);
                    Marshal.StructureToPtr(file, data.File, false);
                    try {
                        Require(WinVerifyTrust(new IntPtr(-1), ref action, ref data) == 0 && data.State != IntPtr.Zero);
                        IntPtr provider = WTHelperProvDataFromStateData(data.State);
                        Require(provider != IntPtr.Zero);
                        IntPtr signer = WTHelperGetProvSignerFromChain(provider, 0, false, 0);
                        Require(signer != IntPtr.Zero);
                        IntPtr leaf = WTHelperGetProvCertFromChain(signer, 0);
                        // CRYPT_PROVIDER_CERT begins with a DWORD, then the aligned certificate pointer.
                        Require(leaf != IntPtr.Zero && Marshal.ReadInt32(leaf) >= 2 * IntPtr.Size);
                        IntPtr cert = Marshal.ReadIntPtr(leaf, IntPtr.Size);
                        Require(cert != IntPtr.Zero);
                        StringBuilder publisher = new StringBuilder(256);
                        Require(CertGetNameStringW(cert, 4, 0, IntPtr.Zero, publisher, 256) > 1);
                        Require(String.Equals(publisher.ToString(), "Roblox Corporation", StringComparison.OrdinalIgnoreCase));
                    } finally {
                        data.StateAction = 2; // WTD_STATEACTION_CLOSE
                        WinVerifyTrust(new IntPtr(-1), ref action, ref data);
                    }
                } finally {
                    Marshal.FreeHGlobal(data.File);
                    Marshal.FreeHGlobal(file.Path);
                }
            }
        }
        public ReliefTarget(int pid) {
            Interactive();
            Require(!Attempted && pid > 0 && pid != GetCurrentProcessId());
            id = pid;
            process = OpenProcess(Query | SetQuota, false, pid);
            try {
                Require(!process.IsInvalid);
                creation = StartTime();
                Session = CheckOwner();
                image = ImageName();
                Require(StandardPath(image, Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData))
                    || StandardPath(image, Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles))
                    || StandardPath(image, Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86)));
                CheckSignature(image);
            } catch { process.Dispose(); throw; }
        }
        public double MeasureMiB() {
            Require(StartTime() == creation && CheckOwner() == Session && ImageName() == image);
            Counters info = new Counters();
            info.Size = (uint)Marshal.SizeOf(typeof(Counters));
            Require(GetProcessMemoryInfo(process, ref info, info.Size));
            return info.WorkingSet.ToUInt64() / 1048576.0;
        }
        public double TrimOnce(string answer) {
            Interactive();
            Require(String.Equals(answer, "TRIM " + id, StringComparison.Ordinal));
            CheckSignature(image);
            double before = MeasureMiB();
            Require(System.Threading.Interlocked.Exchange(ref attempted, 1) == 0);
            Require(EmptyWorkingSet(process));
            return before;
        }
        public void Dispose() { process.Dispose(); }
    }
}
'@
}

function Open-VenixReliefTarget {
    param([int]$TargetId)
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT -or
        $Host.Name -ne 'ConsoleHost' -or
        (Get-Variable -Name PSSenderInfo -ValueOnly -ErrorAction SilentlyContinue)) {
        throw 'A local Windows console is required.'
    }
    Initialize-VenixReliefType
    if ([Venix.ReliefTarget]::Attempted) { return $null }
    return [Venix.ReliefTarget]::new($TargetId)
}

function Wait-VenixReliefSample {
    param([System.Diagnostics.Stopwatch]$Clock, [int]$Seconds)
    $remaining = $Seconds * 1000 - $Clock.ElapsedMilliseconds
    if ($remaining -gt 0) { Start-Sleep -Milliseconds ([int]$remaining) }
}

function Invoke-VenixRelief {
    [CmdletBinding(PositionalBinding = $false)]
    param(
        [Parameter(Mandatory = $true)][ValidateRange(1,2147483647)][int]$TargetId,
        [string]$ExpectedStartUtc
    )

    $target = $null
    $failure = 'Cannot verify this PID. Use a non-elevated Windows console in the same session as your official desktop player. Access, identity or offline signature checks may have failed.'
    try {
        $target = Open-VenixReliefTarget -TargetId $TargetId
        if ($null -eq $target) {
            $failure = 'A trim was already attempted in this console process. Use Capture to observe memory.'
            throw $failure
        }
        if ($PSBoundParameters.ContainsKey('ExpectedStartUtc')) {
            $failure = 'The game changed or its start time could not be verified. Capture again.'
            $expected = [datetime]::ParseExact($ExpectedStartUtc, 'o', [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::RoundtripKind)
            # CIM can drop part of a millisecond from the native FILETIME.
            if ($expected.Kind -ne [DateTimeKind]::Utc -or
                [math]::Abs(($target.StartedUtc - $expected).Ticks) -ge [TimeSpan]::TicksPerMillisecond) {
                throw $failure
            }
            $failure = 'Cannot read this player safely. No trim was requested.'
        }
        $preview = $target.MeasureMiB()
        Write-Host ('RobloxPlayerBeta.exe | PID {0} | Session {1} | Started {2:u}' -f $TargetId, $target.Session, $target.StartedUtc)
        Write-Host ('Total working set now {0:N1} MiB (includes shared pages).' -f $preview)
        Write-Host 'One trim may cause stutter or paging. Windows can bring pages back immediately.'
        Write-Host 'This does not reduce allocations or set a cap. Allow 60 seconds to observe the result.'
        $phrase = "TRIM $TargetId"
        $failure = 'Confirmation was unavailable. No trim was requested.'
        $answer = Read-Host -Prompt "Type $phrase to continue, or press Enter to cancel"
        if ($answer -cne $phrase) {
            Write-Host 'Cancelled. No trim requested.'
            return
        }

        $failure = 'The safety checks or Windows trim request failed. No retry was attempted.'
        $before = $target.TrimOnce($answer)
        $clock = [System.Diagnostics.Stopwatch]::StartNew()
        $failure = 'The trim ran once. Observation stopped because the process ended or a reading failed.'
        $after = $target.MeasureMiB()
        Write-Host ('Before {0:N1} MiB | Immediately after {1:N1} MiB' -f $before, $after)
        foreach ($seconds in 30,60) {
            Wait-VenixReliefSample -Clock $clock -Seconds $seconds
            $reading = $target.MeasureMiB()
            Write-Host ('At {0:N1}s | {1:N1} MiB | Change from baseline {2:+0.0;-0.0;0.0} MiB' -f $clock.Elapsed.TotalSeconds, $reading, ($reading - $before))
        }
        $rebound = $reading - $after
        Write-Host ('Change since immediate reading {0:+0.0;-0.0;0.0} MiB. Positive means pages returned or new pages were loaded.' -f $rebound)
        Write-Host 'Working set changes are not equivalent to system RAM savings.'
    }
    catch { throw $failure }
    finally {
        if ($null -ne $target) { $target.Dispose() }
    }
}
