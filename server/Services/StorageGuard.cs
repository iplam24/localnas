using System.Text.Json;
using Microsoft.Extensions.Options;
using UpAnh.Server.Options;

namespace UpAnh.Server.Services;

public sealed record DriveStats(long TotalBytes, long FreeBytes);

public sealed record DriveOption(
    string Name,
    string Root,
    string Label,
    string DriveType,
    string Format,
    long TotalBytes,
    long FreeBytes,
    bool IsCurrent,
    bool HasExistingVault,
    string SuggestedVaultPath
);

public sealed record PoolVaultStatus(
    string VaultPath,
    string Root,
    long TotalBytes,
    long FreeBytes,
    bool Online,
    bool IsPrimary,
    bool IsActiveWriteTarget
);

public sealed class StorageGuard
{
    public const string MarkerFileName = ".upanh-vault";
    private const string OverrideFileName = "vault-config.json";
    private const long FallbackMinBytes = 50L * 1024 * 1024;

    private readonly UpAnhOptions _options;
    private volatile string[] _vaultPaths;
    private volatile int _minFreeSpaceGb = 2;

    public StorageGuard(IOptions<UpAnhOptions> options)
    {
        _options = options.Value;
        var (paths, minGb) = LoadConfiguredOrOverridePool(_options.VaultPath, _options.VaultConfigFile);
        _vaultPaths = paths;
        _minFreeSpaceGb = minGb;
    }

    public string VaultPath => _vaultPaths[0];
    public IReadOnlyList<string> VaultPaths => _vaultPaths;
    public int MinFreeSpaceGb => _minFreeSpaceGb;
    public long MinFreeSpaceBytes => (long)_minFreeSpaceGb * 1024L * 1024L * 1024L;

    public string MarkerPath => Path.Combine(VaultPath, MarkerFileName);
    public string OriginalsDir => Path.Combine(VaultPath, "originals");
    public string FilesDir => Path.Combine(VaultPath, "files");
    public string ThumbsDir => Path.Combine(VaultPath, "thumbs");
    public string StagingDir => Path.Combine(VaultPath, "staging");
    public string DbDir => Path.Combine(VaultPath, "db");
    public string DbPath => Path.Combine(DbDir, "upanh.db");

    public void InitializeIfConfigured()
    {
        if (!_options.AutoCreateVaultMarker)
        {
            foreach (var v in _vaultPaths)
            {
                if (IsVaultOnline(v))
                {
                    EnsureVaultSubdirectories(v);
                }
            }
            return;
        }

        foreach (var v in _vaultPaths)
        {
            Directory.CreateDirectory(v);
            EnsureVaultSubdirectories(v);
            var marker = Path.Combine(v, MarkerFileName);
            if (!File.Exists(marker))
            {
                File.WriteAllText(marker, $"upanh-vault-created={DateTime.UtcNow:O}\n");
            }
        }
    }

    public bool IsVaultOnline(string vaultPath)
    {
        if (string.IsNullOrWhiteSpace(vaultPath))
            return false;

        return Directory.Exists(vaultPath) && File.Exists(Path.Combine(vaultPath, MarkerFileName));
    }

    public bool IsOnline() => IsVaultOnline(VaultPath);

    public bool EnsureOnline()
    {
        if (!IsOnline())
            return false;

        EnsureVaultSubdirectories(VaultPath);
        return true;
    }

    public void EnsureSubdirectories() => EnsureVaultSubdirectories(VaultPath);

    public void EnsureVaultSubdirectories(string vaultPath)
    {
        Directory.CreateDirectory(Path.Combine(vaultPath, "originals"));
        Directory.CreateDirectory(Path.Combine(vaultPath, "files"));
        Directory.CreateDirectory(Path.Combine(vaultPath, "thumbs"));
        Directory.CreateDirectory(Path.Combine(vaultPath, "staging"));
        Directory.CreateDirectory(Path.Combine(vaultPath, "db"));
    }

    public string? SelectWritableVault(long requiredBytes)
    {
        var pool = _vaultPaths;
        var minReserve = MinFreeSpaceBytes;

        // Pass 1: Respect priority order and MinFreeSpaceGb reserve
        foreach (var v in pool)
        {
            if (!IsVaultOnline(v))
                continue;

            var free = GetAvailableFreeBytes(v);
            if (free >= requiredBytes + minReserve)
            {
                EnsureVaultSubdirectories(v);
                return v;
            }
        }

        // Pass 2: All online drives are below MinFreeSpaceGb — pick the one with highest free space (>= required + 50MB)
        string? bestVault = null;
        long bestFree = -1;
        foreach (var v in pool)
        {
            if (!IsVaultOnline(v))
                continue;

            var free = GetAvailableFreeBytes(v);
            if (free >= requiredBytes + FallbackMinBytes && free > bestFree)
            {
                bestFree = free;
                bestVault = v;
            }
        }

        if (bestVault is not null)
        {
            EnsureVaultSubdirectories(bestVault);
        }

        return bestVault;
    }

    public List<PoolVaultStatus> GetPoolStatuses()
    {
        var active = SelectWritableVault(0);
        var pool = _vaultPaths;
        var result = new List<PoolVaultStatus>(pool.Length);

        for (int i = 0; i < pool.Length; i++)
        {
            var v = pool[i];
            var root = Path.GetPathRoot(v) ?? v;
            long total = 0;
            long free = 0;
            try
            {
                var di = new DriveInfo(root);
                if (di.IsReady)
                {
                    total = di.TotalSize;
                    free = di.AvailableFreeSpace;
                }
            }
            catch
            {
                // ignore
            }

            result.Add(new PoolVaultStatus(
                v,
                root,
                total,
                free,
                IsVaultOnline(v),
                i == 0,
                string.Equals(v, active, StringComparison.OrdinalIgnoreCase)));
        }

        return result;
    }

    public List<DriveOption> ListDrives()
    {
        var list = new List<DriveOption>();
        var pool = _vaultPaths;

        foreach (var d in DriveInfo.GetDrives())
        {
            try
            {
                if (!d.IsReady)
                    continue;
                if (d.DriveType is not (DriveType.Fixed or DriveType.Removable or DriveType.Network))
                    continue;

                var root = d.RootDirectory.FullName;
                var suggested = Path.Combine(root, "UpAnhVault");
                var hasExisting = File.Exists(Path.Combine(suggested, MarkerFileName));
                var isCurrent = pool.Any(v => v.StartsWith(root, StringComparison.OrdinalIgnoreCase));

                list.Add(new DriveOption(
                    d.Name.TrimEnd('\\'),
                    root,
                    string.IsNullOrWhiteSpace(d.VolumeLabel) ? "Ổ đĩa" : d.VolumeLabel,
                    d.DriveType.ToString(),
                    d.DriveFormat,
                    d.TotalSize,
                    d.AvailableFreeSpace,
                    isCurrent,
                    hasExisting,
                    suggested));
            }
            catch
            {
                // Skip inaccessible drive
            }
        }

        return list;
    }

    public void SwitchVaultPath(string newVaultPath)
    {
        SetVaultPool([newVaultPath], _minFreeSpaceGb);
    }

    public void SetVaultPool(IReadOnlyList<string> newVaultPaths, int minFreeSpaceGb)
    {
        if (newVaultPaths is null || newVaultPaths.Count == 0)
            throw new ArgumentException("Phải chọn ít nhất 1 ổ cứng hoặc thư mục lưu trữ.");

        var normalized = new List<string>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        foreach (var raw in newVaultPaths)
        {
            if (string.IsNullOrWhiteSpace(raw) || !Path.IsPathRooted(raw.Trim()))
                throw new ArgumentException($"Đường dẫn không hợp lệ: \"{raw}\". Phải là đường dẫn đầy đủ (ví dụ: E:\\UpAnhVault).");

            var full = Path.GetFullPath(raw.Trim());
            if (seen.Add(full))
            {
                normalized.Add(full);
            }
        }

        if (normalized.Count == 0)
            throw new ArgumentException("Phải chọn ít nhất 1 ổ cứng hoặc thư mục lưu trữ.");

        var clampedMinGb = Math.Clamp(minFreeSpaceGb, 0, 500);

        foreach (var full in normalized)
        {
            try
            {
                Directory.CreateDirectory(full);
                EnsureVaultSubdirectories(full);

                var marker = Path.Combine(full, MarkerFileName);
                if (!File.Exists(marker))
                {
                    File.WriteAllText(marker, $"upanh-vault-created={DateTime.UtcNow:O}\n");
                }

                var probe = Path.Combine(full, "db", ".write_test");
                File.WriteAllText(probe, "ok");
                File.Delete(probe);
            }
            catch (UnauthorizedAccessException ex)
            {
                ex.Data["TargetPath"] = full;
                throw;
            }
        }

        SaveOverridePool(normalized, clampedMinGb, _options.VaultConfigFile);
        _vaultPaths = normalized.ToArray();
        _minFreeSpaceGb = clampedMinGb;
    }

    public string ResolveVaultRelativePath(string relativePath) => ResolvePath(null, relativePath);

    public string ResolvePath(string? storageRoot, string relativePath)
    {
        var baseRoot = string.IsNullOrWhiteSpace(storageRoot) ? VaultPath : Path.GetFullPath(storageRoot);
        var normalized = relativePath.Replace('/', Path.DirectorySeparatorChar).TrimStart(Path.DirectorySeparatorChar);
        var full = Path.GetFullPath(Path.Combine(baseRoot, normalized));
        if (!full.StartsWith(baseRoot, StringComparison.OrdinalIgnoreCase))
        {
            throw new InvalidOperationException("Invalid relative vault path.");
        }
        return full;
    }

    public DriveStats? GetDriveStats()
    {
        try
        {
            var seenRoots = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            long total = 0;
            long free = 0;

            foreach (var v in _vaultPaths)
            {
                var root = Path.GetPathRoot(v);
                if (string.IsNullOrEmpty(root) || !seenRoots.Add(root))
                    continue;

                var drive = new DriveInfo(root);
                if (!drive.IsReady)
                    continue;

                total += drive.TotalSize;
                free += drive.AvailableFreeSpace;
            }

            return seenRoots.Count > 0 ? new DriveStats(total, free) : null;
        }
        catch
        {
            return null;
        }
    }

    private static long GetAvailableFreeBytes(string vaultPath)
    {
        try
        {
            var root = Path.GetPathRoot(vaultPath);
            if (string.IsNullOrEmpty(root))
                return 0;

            var drive = new DriveInfo(root);
            return drive.IsReady ? drive.AvailableFreeSpace : 0;
        }
        catch
        {
            return 0;
        }
    }

    private static (string[] Paths, int MinFreeSpaceGb) LoadConfiguredOrOverridePool(string defaultPath, string? customConfigFile)
    {
        var candidates = new List<string>();
        if (!string.IsNullOrWhiteSpace(customConfigFile))
        {
            candidates.Add(Path.GetFullPath(customConfigFile.Trim()));
        }
        else
        {
            var progData = Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData);
            if (!string.IsNullOrEmpty(progData))
            {
                candidates.Add(Path.Combine(progData, "UpAnh", OverrideFileName));
            }
            candidates.Add(Path.Combine(AppContext.BaseDirectory, OverrideFileName));
        }

        string[]? bestPaths = null;
        int bestMinGb = 2;
        DateTime bestTime = DateTime.MinValue;

        foreach (var file in candidates)
        {
            try
            {
                if (!File.Exists(file))
                    continue;

                var mtime = File.GetLastWriteTimeUtc(file);
                if (mtime < bestTime)
                    continue;

                using var doc = JsonDocument.Parse(File.ReadAllText(file));
                var rootEl = doc.RootElement;
                var parsedPaths = new List<string>();
                var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

                if (rootEl.TryGetProperty("vaultPaths", out var arrEl) && arrEl.ValueKind == JsonValueKind.Array)
                {
                    foreach (var item in arrEl.EnumerateArray())
                    {
                        var val = item.GetString();
                        if (!string.IsNullOrWhiteSpace(val))
                        {
                            var full = Path.GetFullPath(val.Trim());
                            if (seen.Add(full)) parsedPaths.Add(full);
                        }
                    }
                }

                if (parsedPaths.Count == 0 &&
                    rootEl.TryGetProperty("vaultPath", out var singleEl) &&
                    !string.IsNullOrWhiteSpace(singleEl.GetString()))
                {
                    parsedPaths.Add(Path.GetFullPath(singleEl.GetString()!.Trim()));
                }

                if (parsedPaths.Count > 0)
                {
                    bestTime = mtime;
                    bestPaths = parsedPaths.ToArray();
                    if (rootEl.TryGetProperty("minFreeSpaceGb", out var minEl) && minEl.TryGetInt32(out var minVal))
                    {
                        bestMinGb = Math.Clamp(minVal, 0, 500);
                    }
                }
            }
            catch
            {
                // Ignore malformed override file
            }
        }

        return (bestPaths ?? [Path.GetFullPath(defaultPath)], bestMinGb);
    }

    private static void SaveOverridePool(IReadOnlyList<string> vaultPaths, int minFreeSpaceGb, string? customConfigFile)
    {
        var json = JsonSerializer.Serialize(new
        {
            vaultPath = vaultPaths[0],
            vaultPaths,
            minFreeSpaceGb
        });

        var targets = new List<string>();
        if (!string.IsNullOrWhiteSpace(customConfigFile))
        {
            targets.Add(Path.GetFullPath(customConfigFile.Trim()));
        }
        else
        {
            var progData = Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData);
            if (!string.IsNullOrEmpty(progData))
            {
                targets.Add(Path.Combine(progData, "UpAnh", OverrideFileName));
            }
            targets.Add(Path.Combine(AppContext.BaseDirectory, OverrideFileName));
        }

        foreach (var target in targets)
        {
            try
            {
                var dir = Path.GetDirectoryName(target)!;
                Directory.CreateDirectory(dir);
                File.WriteAllText(target, json);
                return;
            }
            catch
            {
                // Try fallback target
            }
        }

        throw new UnauthorizedAccessException("Không lưu được cấu hình vault-config.json.");
    }
}
