using System.Diagnostics;
using System.Text.RegularExpressions;
using UpAnh.Server.Data;

namespace UpAnh.Server.Services;

public sealed record TunnelStatus(
    bool Running,
    bool Starting,
    string? TunnelUrl,
    string? CustomPublicUrl,
    string? EffectivePublicUrl,
    bool ShareOnly,
    string? LastError
);

public sealed partial class PublicTunnelService : IHostedService, IDisposable
{
    private const string CustomPublicUrlKey = "public_custom_url";
    private const string ShareOnlyKey = "public_share_only";
    private const string CloudflaredDownloadUrl =
        "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-windows-amd64.exe";

    private readonly StorageGuard _storage;
    private readonly UpAnhDb _db;
    private readonly object _lock = new();
    private readonly SemaphoreSlim _startStopGate = new(1, 1);

    private Process? _process;
    private string? _tunnelUrl;
    private bool _starting;
    private string? _lastError;

    private bool _settingsLoaded;
    private string? _customPublicUrl;
    private bool _shareOnly = true;

    public PublicTunnelService(StorageGuard storage, UpAnhDb db)
    {
        _storage = storage;
        _db = db;
    }

    [GeneratedRegex(@"https://[a-z0-9-]+\.trycloudflare\.com", RegexOptions.IgnoreCase)]
    private static partial Regex TryCloudflareRegex();

    public bool ShareOnly
    {
        get
        {
            EnsureSettingsLoaded();
            return _shareOnly;
        }
    }

    public string? GetPublicBaseUrl()
    {
        EnsureSettingsLoaded();
        if (!string.IsNullOrWhiteSpace(_customPublicUrl))
            return _customPublicUrl;

        lock (_lock)
        {
            if (_process is { HasExited: false } && !string.IsNullOrWhiteSpace(_tunnelUrl))
                return _tunnelUrl;
        }
        return null;
    }

    public TunnelStatus GetStatus()
    {
        EnsureSettingsLoaded();
        lock (_lock)
        {
            var running = _process is { HasExited: false } && !string.IsNullOrWhiteSpace(_tunnelUrl);
            var activeTunnel = _process is { HasExited: false } ? _tunnelUrl : null;
            var effective = !string.IsNullOrWhiteSpace(_customPublicUrl)
                ? _customPublicUrl
                : (running ? activeTunnel : null);

            return new TunnelStatus(
                Running: running,
                Starting: _starting,
                TunnelUrl: activeTunnel,
                CustomPublicUrl: _customPublicUrl,
                EffectivePublicUrl: effective,
                ShareOnly: _shareOnly,
                LastError: _lastError);
        }
    }

    public TunnelStatus UpdateConfig(string? customPublicUrl, bool? shareOnly)
    {
        EnsureSettingsLoaded();
        string? cleanedUrl = _customPublicUrl;
        if (customPublicUrl is not null)
        {
            var trimmed = customPublicUrl.Trim().TrimEnd('/');
            if (string.IsNullOrWhiteSpace(trimmed))
            {
                cleanedUrl = null;
            }
            else
            {
                if (!trimmed.StartsWith("http://", StringComparison.OrdinalIgnoreCase) &&
                    !trimmed.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
                {
                    throw new ArgumentException("Domain public phải bắt đầu bằng http:// hoặc https://");
                }
                cleanedUrl = trimmed;
            }
        }

        var nextShareOnly = shareOnly ?? _shareOnly;

        if (_storage.IsOnline())
        {
            using var conn = _db.OpenConnection();
            SaveSetting(conn, CustomPublicUrlKey, cleanedUrl ?? string.Empty);
            SaveSetting(conn, ShareOnlyKey, nextShareOnly ? "1" : "0");
        }

        lock (_lock)
        {
            _customPublicUrl = cleanedUrl;
            _shareOnly = nextShareOnly;
        }

        return GetStatus();
    }

    public async Task<TunnelStatus> StartQuickTunnelAsync(int localPort, CancellationToken ct)
    {
        EnsureSettingsLoaded();
        await _startStopGate.WaitAsync(ct);
        try
        {
            lock (_lock)
            {
                if (_process is { HasExited: false } && !string.IsNullOrWhiteSpace(_tunnelUrl))
                    return GetStatus();
            }

            StopProcessLocked();

            lock (_lock)
            {
                _starting = true;
                _lastError = null;
                _tunnelUrl = null;
            }

            var exePath = await ResolveOrDownloadCloudflaredAsync(ct);
            var targetPort = localPort > 0 ? localPort : 9800;

            var tcs = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
            var proc = new Process
            {
                StartInfo = new ProcessStartInfo
                {
                    FileName = exePath,
                    Arguments = $"tunnel --url http://127.0.0.1:{targetPort} --no-autoupdate",
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    UseShellExecute = false,
                    CreateNoWindow = true,
                },
                EnableRaisingEvents = true
            };

            void HandleLine(string? line)
            {
                if (string.IsNullOrWhiteSpace(line))
                    return;

                var m = TryCloudflareRegex().Match(line);
                if (m.Success)
                {
                    var url = m.Value.TrimEnd('/');
                    lock (_lock)
                    {
                        _tunnelUrl = url;
                        _starting = false;
                        _lastError = null;
                    }
                    tcs.TrySetResult(url);
                }
            }

            proc.OutputDataReceived += (_, e) => HandleLine(e.Data);
            proc.ErrorDataReceived += (_, e) => HandleLine(e.Data);
            proc.Exited += (_, _) =>
            {
                lock (_lock)
                {
                    if (ReferenceEquals(_process, proc))
                    {
                        _starting = false;
                        if (string.IsNullOrWhiteSpace(_tunnelUrl))
                        {
                            _lastError ??= $"cloudflared đã dừng (exit {proc.ExitCode}).";
                        }
                        _tunnelUrl = null;
                    }
                }
                tcs.TrySetException(new InvalidOperationException("cloudflared đã thoát trước khi cấp link Public."));
            };

            if (!proc.Start())
                throw new InvalidOperationException("Không thể khởi chạy tiến trình cloudflared.exe.");

            lock (_lock)
            {
                _process = proc;
            }

            proc.BeginOutputReadLine();
            proc.BeginErrorReadLine();

            using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeoutCts.CancelAfter(TimeSpan.FromSeconds(28));
            using var reg = timeoutCts.Token.Register(() =>
                tcs.TrySetException(new TimeoutException("Hết thời gian chờ Cloudflare cấp link Public (28s).")));

            await tcs.Task;
            return GetStatus();
        }
        catch (Exception ex)
        {
            lock (_lock)
            {
                _starting = false;
                _lastError = ex.Message;
            }
            StopProcessLocked();
            return GetStatus();
        }
        finally
        {
            _startStopGate.Release();
        }
    }

    public TunnelStatus StopQuickTunnel()
    {
        StopProcessLocked();
        lock (_lock)
        {
            _lastError = null;
        }
        return GetStatus();
    }

    public Task StartAsync(CancellationToken cancellationToken) => Task.CompletedTask;

    public Task StopAsync(CancellationToken cancellationToken)
    {
        StopProcessLocked();
        return Task.CompletedTask;
    }

    public void Dispose()
    {
        StopProcessLocked();
        _startStopGate.Dispose();
    }

    private void StopProcessLocked()
    {
        Process? toKill;
        lock (_lock)
        {
            toKill = _process;
            _process = null;
            _tunnelUrl = null;
            _starting = false;
        }

        if (toKill is not null)
        {
            try
            {
                if (!toKill.HasExited)
                    toKill.Kill(entireProcessTree: true);
            }
            catch
            {
                // Best effort process termination
            }
            finally
            {
                toKill.Dispose();
            }
        }
    }

    private async Task<string> ResolveOrDownloadCloudflaredAsync(CancellationToken ct)
    {
        var candidates = new List<string>
        {
            Path.Combine(AppContext.BaseDirectory, "cloudflared.exe"),
            @"C:\ProgramData\UpAnh\cloudflared.exe",
        };
        if (_storage.IsOnline())
        {
            candidates.Add(Path.Combine(_storage.VaultPath, "bin", "cloudflared.exe"));
        }
        candidates.Add(Path.Combine(Path.GetTempPath(), "upanh-cloudflared.exe"));

        foreach (var path in candidates)
        {
            if (File.Exists(path) && new FileInfo(path).Length > 1_000_000)
                return path;
        }

        var pathCmd = FindInPath("cloudflared.exe");
        if (!string.IsNullOrEmpty(pathCmd))
            return pathCmd;

        // Auto-download official cloudflared Windows binary
        string? downloadTarget = null;
        foreach (var candidate in candidates)
        {
            try
            {
                var dir = Path.GetDirectoryName(candidate);
                if (!string.IsNullOrEmpty(dir))
                    Directory.CreateDirectory(dir);

                var probe = Path.Combine(dir!, $".write-test-{Guid.NewGuid():N}");
                await File.WriteAllTextAsync(probe, "ok", ct);
                File.Delete(probe);
                downloadTarget = candidate;
                break;
            }
            catch
            {
                // Try next writable directory
            }
        }

        downloadTarget ??= Path.Combine(Path.GetTempPath(), "upanh-cloudflared.exe");
        var tempFile = $"{downloadTarget}.dl";

        using var http = new HttpClient { Timeout = TimeSpan.FromMinutes(3) };
        using var resp = await http.GetAsync(CloudflaredDownloadUrl, HttpCompletionOption.ResponseHeadersRead, ct);
        resp.EnsureSuccessStatusCode();

        await using (var src = await resp.Content.ReadAsStreamAsync(ct))
        await using (var dst = new FileStream(tempFile, FileMode.Create, FileAccess.Write, FileShare.None))
        {
            await src.CopyToAsync(dst, ct);
        }

        File.Move(tempFile, downloadTarget, overwrite: true);
        return downloadTarget;
    }

    private static string? FindInPath(string fileName)
    {
        var envPath = Environment.GetEnvironmentVariable("PATH");
        if (string.IsNullOrWhiteSpace(envPath))
            return null;

        foreach (var dir in envPath.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
        {
            try
            {
                var full = Path.Combine(dir.Trim(), fileName);
                if (File.Exists(full))
                    return full;
            }
            catch
            {
                // Ignore invalid PATH segments
            }
        }
        return null;
    }

    private void EnsureSettingsLoaded()
    {
        if (_settingsLoaded || !_storage.IsOnline())
            return;

        lock (_lock)
        {
            if (_settingsLoaded || !_storage.IsOnline())
                return;

            try
            {
                using var conn = _db.OpenConnection();
                var url = ReadSetting(conn, CustomPublicUrlKey);
                var shareOnlyVal = ReadSetting(conn, ShareOnlyKey);
                _customPublicUrl = string.IsNullOrWhiteSpace(url) ? null : url.Trim().TrimEnd('/');
                _shareOnly = shareOnlyVal != "0";
                _settingsLoaded = true;
            }
            catch
            {
                // Ignore transient DB init timing
            }
        }
    }

    private static string? ReadSetting(Microsoft.Data.Sqlite.SqliteConnection conn, string key)
    {
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT value FROM settings WHERE key = $k LIMIT 1;";
        cmd.Parameters.AddWithValue("$k", key);
        var res = cmd.ExecuteScalar();
        return res is null || res == DBNull.Value ? null : res.ToString();
    }

    private static void SaveSetting(Microsoft.Data.Sqlite.SqliteConnection conn, string key, string value)
    {
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            INSERT INTO settings (key, value) VALUES ($k, $v)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value;
            """;
        cmd.Parameters.AddWithValue("$k", key);
        cmd.Parameters.AddWithValue("$v", value);
        cmd.ExecuteNonQuery();
    }
}
