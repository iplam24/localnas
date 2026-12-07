namespace UpAnh.Server.Options;

public sealed class UpAnhOptions
{
    public const string SectionName = "UpAnh";

    public string VaultPath { get; set; } = @"D:\UpAnhVault";
    public string InitialAdminPassword { get; set; } = "upanh123";
    public int ChunkSizeBytes { get; set; } = 8 * 1024 * 1024;
    public int MaxChunkSizeBytes { get; set; } = 32 * 1024 * 1024;
    public int StagingTtlHours { get; set; } = 24;
    public int ThumbnailMaxWidth { get; set; } = 400;
    public int ThumbnailQuality { get; set; } = 78;
    public bool AutoCreateVaultMarker { get; set; } = false;
    public string? VaultConfigFile { get; set; }
}
