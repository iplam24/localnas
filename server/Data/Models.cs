namespace UpAnh.Server.Data;

public sealed record MediaItem(
    long Id,
    string Sha256,
    string FileName,
    string RelativePath,
    string? ThumbPath,
    string MimeType,
    string MediaType,
    long FileSize,
    int? Width,
    int? Height,
    string TakenAt,
    string UploadedAt,
    string? AlbumName,
    string? DeviceName,
    bool IsFavorite = false,
    string? DeletedAt = null,
    string? StorageRoot = null
);

public sealed record UploadSession(
    string UploadId,
    string Sha256,
    string FileName,
    long FileSize,
    string MimeType,
    string? TakenAt,
    string? AlbumName,
    string? DeviceName,
    long ReceivedBytes,
    string CreatedAt,
    string UpdatedAt,
    string? StorageRoot = null
);

public sealed record DeviceTokenInfo(
    long Id,
    string Name,
    string TokenPrefix,
    string CreatedAt,
    string? LastUsedAt
);

public sealed record AlbumCount(
    string Name,
    long Count
);

public sealed record MediaStatsSummary(
    long TotalPhotos,
    long TotalVideos,
    long TotalBytes,
    string? LastUploadedAt
);
