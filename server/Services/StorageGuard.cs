using Microsoft.Extensions.Options;
using UpAnh.Server.Options;

namespace UpAnh.Server.Services;

public sealed record DriveStats(long TotalBytes, long FreeBytes);

public sealed class StorageGuard
{
    public const string MarkerFileName = ".upanh-vault";
    private readonly UpAnhOptions _options;

    public StorageGuard(IOptions<UpAnhOptions> options)
    {
        _options = options.Value;
        VaultPath = Path.GetFullPath(_options.VaultPath);
    }

    public string VaultPath { get; }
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
            if (IsOnline())
            {
                EnsureSubdirectories();
            }
            return;
        }

        Directory.CreateDirectory(VaultPath);
        EnsureSubdirectories();
        if (!File.Exists(MarkerPath))
        {
            File.WriteAllText(MarkerPath, $"upanh-vault-created={DateTime.UtcNow:O}\n");
        }
    }

    public bool IsOnline()
    {
        if (string.IsNullOrWhiteSpace(VaultPath))
            return false;

        return Directory.Exists(VaultPath) && File.Exists(MarkerPath);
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

    public string ResolveVaultRelativePath(string relativePath)
    {
        var normalized = relativePath.Replace('/', Path.DirectorySeparatorChar).TrimStart(Path.DirectorySeparatorChar);
        var full = Path.GetFullPath(Path.Combine(VaultPath, normalized));
        if (!full.StartsWith(VaultPath, StringComparison.OrdinalIgnoreCase))
        {
            throw new InvalidOperationException("Invalid relative vault path.");
        }
        return full;
    }

    public DriveStats? GetDriveStats()
    {
        try
        {
            var root = Path.GetPathRoot(VaultPath);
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
}
