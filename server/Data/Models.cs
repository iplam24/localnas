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

public sealed record FolderInfo(
    long Id,
    string Name,
    long? ParentId,
    string Color,
    string CreatedAt,
    string UpdatedAt,
    long ItemCount,
    long SubfolderCount,
    List<long> PreviewMediaIds,
    string? ActiveShareToken
);

public sealed record BreadcrumbItem(
    long? Id,
    string Name
);

public sealed record ShareRecord(
    long Id,
    string Token,
    string TargetType,
    long? TargetId,
    string Title,
    string? Description,
    bool HasPassword,
    bool AllowDownload,
    string? ExpiresAt,
    bool IsActive,
    long ViewCount,
    long DownloadCount,
    string CreatedAt,
    long ItemCount,
    string TargetName
);
