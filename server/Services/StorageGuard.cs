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

public sealed class StorageGuard
{
    public const string MarkerFileName = ".upanh-vault";
    private const string OverrideFileName = "vault-config.json";

    private readonly UpAnhOptions _options;
    private volatile string _vaultPath;

    public StorageGuard(IOptions<UpAnhOptions> options)
    {
        _options = options.Value;
        _vaultPath = LoadConfiguredOrOverrideVaultPath(_options.VaultPath);
    }

    public string VaultPath => _vaultPath;
    public string MarkerPath => Path.Combine(_vaultPath, MarkerFileName);
    public string OriginalsDir => Path.Combine(_vaultPath, "originals");
    public string FilesDir => Path.Combine(_vaultPath, "files");
    public string ThumbsDir => Path.Combine(_vaultPath, "thumbs");
    public string StagingDir => Path.Combine(_vaultPath, "staging");
    public string DbDir => Path.Combine(_vaultPath, "db");
    public string DbPath => Path.Combine(DbDir, "upanh.db");

    public void InitializeIfConfigured()
    {
        if (!_options.AutoCreateVaultMarker)
        {
            if (IsOnline())
            {
                EnsureSubdirectories();
            }
            return;
        }

        Directory.CreateDirectory(_vaultPath);
        EnsureSubdirectories();
        if (!File.Exists(MarkerPath))
        {
            File.WriteAllText(MarkerPath, $"upanh-vault-created={DateTime.UtcNow:O}\n");
        }
    }

    public bool IsOnline()
    {
        var current = _vaultPath;
        if (string.IsNullOrWhiteSpace(current))
            return false;

        return Directory.Exists(current) && File.Exists(Path.Combine(current, MarkerFileName));
    }

    public bool EnsureOnline()
    {
        if (!IsOnline())
            return false;

        EnsureSubdirectories();
        return true;
    }

    public void EnsureSubdirectories()
    {
        Directory.CreateDirectory(OriginalsDir);
        Directory.CreateDirectory(FilesDir);
        Directory.CreateDirectory(ThumbsDir);
        Directory.CreateDirectory(StagingDir);
        Directory.CreateDirectory(DbDir);
    }

    public List<DriveOption> ListDrives()
    {
        var list = new List<DriveOption>();
        var current = _vaultPath;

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
                var isCurrent = !string.IsNullOrEmpty(current) &&
                                current.StartsWith(root, StringComparison.OrdinalIgnoreCase);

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
        if (string.IsNullOrWhiteSpace(newVaultPath) || !Path.IsPathRooted(newVaultPath.Trim()))
            throw new ArgumentException("Đường dẫn thư mục lưu trữ phải là đường dẫn đầy đủ (ví dụ: E:\\UpAnhVault).");

        var full = Path.GetFullPath(newVaultPath.Trim());

        Directory.CreateDirectory(full);
        Directory.CreateDirectory(Path.Combine(full, "originals"));
        Directory.CreateDirectory(Path.Combine(full, "files"));
        Directory.CreateDirectory(Path.Combine(full, "thumbs"));
        Directory.CreateDirectory(Path.Combine(full, "staging"));
        Directory.CreateDirectory(Path.Combine(full, "db"));

        var marker = Path.Combine(full, MarkerFileName);
        if (!File.Exists(marker))
        {
            File.WriteAllText(marker, $"upanh-vault-created={DateTime.UtcNow:O}\n");
        }

        // Verify write/delete permission cleanly
        var probe = Path.Combine(full, "db", ".write_test");
        File.WriteAllText(probe, "ok");
        File.Delete(probe);

        SaveOverrideVaultPath(full);
        _vaultPath = full;
    }

    public string ResolveVaultRelativePath(string relativePath)
    {
        var current = _vaultPath;
        var normalized = relativePath.Replace('/', Path.DirectorySeparatorChar).TrimStart(Path.DirectorySeparatorChar);
        var full = Path.GetFullPath(Path.Combine(current, normalized));
        if (!full.StartsWith(current, StringComparison.OrdinalIgnoreCase))
        {
            throw new InvalidOperationException("Invalid relative vault path.");
        }
        return full;
    }

    public DriveStats? GetDriveStats()
    {
        try
        {
            var root = Path.GetPathRoot(_vaultPath);
            if (string.IsNullOrEmpty(root))
                return null;

            var drive = new DriveInfo(root);
            if (!drive.IsReady)
                return null;

            return new DriveStats(drive.TotalSize, drive.AvailableFreeSpace);
        }
        catch
        {
            return null;
        }
    }

    private static string LoadConfiguredOrOverrideVaultPath(string defaultPath)
    {
        var candidates = new List<string>();
        var progData = Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData);
        if (!string.IsNullOrEmpty(progData))
        {
            candidates.Add(Path.Combine(progData, "UpAnh", OverrideFileName));
        }
        candidates.Add(Path.Combine(AppContext.BaseDirectory, OverrideFileName));

        string? bestPath = null;
        DateTime bestTime = DateTime.MinValue;

        foreach (var file in candidates)
        {
            try
            {
                if (!File.Exists(file))
                    continue;

                var mtime = File.GetLastWriteTimeUtc(file);
                using var doc = JsonDocument.Parse(File.ReadAllText(file));
                if (doc.RootElement.TryGetProperty("vaultPath", out var prop))
                {
                    var val = prop.GetString();
                    if (!string.IsNullOrWhiteSpace(val) && mtime >= bestTime)
                    {
                        bestTime = mtime;
                        bestPath = Path.GetFullPath(val.Trim());
                    }
                }
            }
            catch
            {
                // Ignore malformed override file
            }
        }

        return bestPath ?? Path.GetFullPath(defaultPath);
    }

    private static void SaveOverrideVaultPath(string vaultPath)
    {
        var json = JsonSerializer.Serialize(new { vaultPath });
        var progData = Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData);
        var targets = new List<string>();
        if (!string.IsNullOrEmpty(progData))
        {
            targets.Add(Path.Combine(progData, "UpAnh", OverrideFileName));
        }
        targets.Add(Path.Combine(AppContext.BaseDirectory, OverrideFileName));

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
