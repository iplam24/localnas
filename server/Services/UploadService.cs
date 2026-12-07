using System.Security.Cryptography;
using MetadataExtractor;
using MetadataExtractor.Formats.Exif;
using MetadataExtractor.Formats.QuickTime;
using Microsoft.Extensions.Options;
using UpAnh.Server.Data;
using UpAnh.Server.Options;

namespace UpAnh.Server.Services;

public sealed class InsufficientStorageException(string message) : Exception(message);

public sealed record InitUploadRequest(
    string Sha256,
    string FileName,
    long FileSize,
    string? MimeType,
    string? TakenAt,
    string? AlbumName,
    string? DeviceName
);

public sealed record InitUploadResult(
    bool AlreadyExists,
    string? UploadId,
    long Offset,
    int ChunkSize,
    long? ExistingMediaId
);

public sealed record ChunkAppendResult(
    bool Found,
    bool Conflict,
    bool TooLarge,
    long ExpectedOffset,
    long ReceivedBytes
);

public sealed record CompleteUploadResult(
    bool Success,
    string? Error,
    MediaItem? Media
);

public sealed class UploadService
{
    private const int StreamBufferSize = 65536;
    private const int MaxClientThumbBytes = 512 * 1024;

    private readonly UpAnhDb _db;
    private readonly StorageGuard _storage;
    private readonly ThumbnailQueue _thumbQueue;
    private readonly UpAnhOptions _options;
    private readonly ILogger<UploadService> _logger;

    public UploadService(
        UpAnhDb db,
        StorageGuard storage,
        ThumbnailQueue thumbQueue,
        IOptions<UpAnhOptions> options,
        ILogger<UploadService> logger)
    {
        _db = db;
        _storage = storage;
        _thumbQueue = thumbQueue;
        _options = options.Value;
        _logger = logger;
    }

    public (List<string> Existing, List<string> Missing) CheckHashes(IReadOnlyList<string> sha256List)
    {
        var normalized = sha256List
            .Where(s => !string.IsNullOrWhiteSpace(s))
            .Select(s => s.Trim().ToLowerInvariant())
            .Distinct()
            .ToList();

        if (normalized.Count == 0)
            return ([], []);

        var existingSet = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        using var conn = _db.OpenConnection();
        const int batchSize = 200;
        for (int i = 0; i < normalized.Count; i += batchSize)
        {
            var batch = normalized.Skip(i).Take(batchSize).ToList();
            using var cmd = conn.CreateCommand();
            var paramNames = new List<string>(batch.Count);
            for (int j = 0; j < batch.Count; j++)
            {
                var p = $"$h{j}";
                paramNames.Add(p);
                cmd.Parameters.AddWithValue(p, batch[j]);
            }
            cmd.CommandText = $"SELECT sha256 FROM media_items WHERE sha256 IN ({string.Join(",", paramNames)});";
            using var reader = cmd.ExecuteReader();
            while (reader.Read())
            {
                existingSet.Add(reader.GetString(0));
            }
        }

        var existing = new List<string>();
        var missing = new List<string>();
        foreach (var h in normalized)
        {
            if (existingSet.Contains(h))
                existing.Add(h);
            else
                missing.Add(h);
        }

        return (existing, missing);
    }

    public InitUploadResult InitUpload(InitUploadRequest req)
    {
        var sha = req.Sha256.Trim().ToLowerInvariant();
        if (sha.Length != 64)
            throw new ArgumentException("SHA-256 không hợp lệ.");
        if (req.FileSize <= 0)
            throw new ArgumentException("Kích thước file phải lớn hơn 0.");

        var fileName = Path.GetFileName(string.IsNullOrWhiteSpace(req.FileName) ? "upload.bin" : req.FileName.Trim());
        var mime = InferMimeType(fileName, req.MimeType);

        using var conn = _db.OpenConnection();

        using (var existingCmd = conn.CreateCommand())
        {
            existingCmd.CommandText = "SELECT id FROM media_items WHERE sha256 = $sha LIMIT 1;";
            existingCmd.Parameters.AddWithValue("$sha", sha);
            var existingId = existingCmd.ExecuteScalar();
            if (existingId is not null && existingId != DBNull.Value)
            {
                return new InitUploadResult(true, null, req.FileSize, _options.ChunkSizeBytes, Convert.ToInt64(existingId));
            }
        }

        using (var sessionCmd = conn.CreateCommand())
        {
            sessionCmd.CommandText = """
                SELECT upload_id, received_bytes, storage_root
                FROM upload_sessions
                WHERE sha256 = $sha AND file_size = $size
                ORDER BY updated_at DESC
                LIMIT 1;
                """;
            sessionCmd.Parameters.AddWithValue("$sha", sha);
            sessionCmd.Parameters.AddWithValue("$size", req.FileSize);
            using var reader = sessionCmd.ExecuteReader();
            if (reader.Read())
            {
                var existingUploadId = reader.GetString(0);
                var existingRoot = reader.IsDBNull(2) ? _storage.VaultPath : reader.GetString(2);
                reader.Close();

                if (_storage.IsVaultOnline(existingRoot))
                {
                    var partPath = GetPartPath(existingUploadId, existingRoot);
                    long actualLen = File.Exists(partPath) ? new FileInfo(partPath).Length : 0;
                    if (!File.Exists(partPath))
                    {
                        System.IO.Directory.CreateDirectory(Path.GetDirectoryName(partPath)!);
                        File.Create(partPath).Dispose();
                        actualLen = 0;
                    }

                    using var syncCmd = conn.CreateCommand();
                    syncCmd.CommandText = "UPDATE upload_sessions SET received_bytes = $bytes, updated_at = $now WHERE upload_id = $id;";
                    syncCmd.Parameters.AddWithValue("$bytes", actualLen);
                    syncCmd.Parameters.AddWithValue("$now", DateTime.UtcNow.ToString("O"));
                    syncCmd.Parameters.AddWithValue("$id", existingUploadId);
                    syncCmd.ExecuteNonQuery();

                    return new InitUploadResult(false, existingUploadId, actualLen, _options.ChunkSizeBytes, null);
                }

                // Old drive went offline mid-upload; drop stale session and pick a new writable drive below
                using var delOld = conn.CreateCommand();
                delOld.CommandText = "DELETE FROM upload_sessions WHERE upload_id = $id;";
                delOld.Parameters.AddWithValue("$id", existingUploadId);
                delOld.ExecuteNonQuery();
            }
        }

        var targetRoot = _storage.SelectWritableVault(req.FileSize)
            ?? throw new InsufficientStorageException("Tất cả các ổ cứng đã chọn đều hết dung lượng trống hoặc đang offline.");

        var uploadId = Guid.NewGuid().ToString("N");
        var now = DateTime.UtcNow.ToString("O");
        var newPartPath = GetPartPath(uploadId, targetRoot);
        System.IO.Directory.CreateDirectory(Path.GetDirectoryName(newPartPath)!);
        File.Create(newPartPath).Dispose();

        using (var insCmd = conn.CreateCommand())
        {
            insCmd.CommandText = """
                INSERT INTO upload_sessions
                    (upload_id, sha256, file_name, file_size, mime_type, taken_at, album_name, device_name, received_bytes, created_at, updated_at, storage_root)
                VALUES
                    ($id, $sha, $name, $size, $mime, $taken, $album, $device, 0, $now, $now, $root);
                """;
            insCmd.Parameters.AddWithValue("$id", uploadId);
            insCmd.Parameters.AddWithValue("$sha", sha);
            insCmd.Parameters.AddWithValue("$name", fileName);
            insCmd.Parameters.AddWithValue("$size", req.FileSize);
            insCmd.Parameters.AddWithValue("$mime", mime);
            insCmd.Parameters.AddWithValue("$taken", (object?)req.TakenAt ?? DBNull.Value);
            insCmd.Parameters.AddWithValue("$album", (object?)req.AlbumName ?? DBNull.Value);
            insCmd.Parameters.AddWithValue("$device", (object?)req.DeviceName ?? DBNull.Value);
            insCmd.Parameters.AddWithValue("$now", now);
            insCmd.Parameters.AddWithValue("$root", targetRoot);
            insCmd.ExecuteNonQuery();
        }

        return new InitUploadResult(false, uploadId, 0, _options.ChunkSizeBytes, null);
    }

    public async Task<ChunkAppendResult> AppendChunkAsync(string uploadId, long offset, Stream body, CancellationToken ct)
    {
        long expectedFileSize;
        string storageRoot;
        using (var conn = _db.OpenConnection())
        {
            using var cmd = conn.CreateCommand();
            cmd.CommandText = "SELECT file_size, storage_root FROM upload_sessions WHERE upload_id = $id LIMIT 1;";
            cmd.Parameters.AddWithValue("$id", uploadId);
            using var r = cmd.ExecuteReader();
            if (!r.Read())
                return new ChunkAppendResult(false, false, false, 0, 0);

            expectedFileSize = r.GetInt64(0);
            storageRoot = r.IsDBNull(1) ? _storage.VaultPath : r.GetString(1);
        }

        var partPath = GetPartPath(uploadId, storageRoot);
        long currentLen = File.Exists(partPath) ? new FileInfo(partPath).Length : 0;

        if (offset != currentLen)
            return new ChunkAppendResult(true, true, false, currentLen, currentLen);

        long writtenTotal = currentLen;
        var buffer = new byte[StreamBufferSize];

        await using (var fs = new FileStream(partPath, FileMode.Append, FileAccess.Write, FileShare.None, StreamBufferSize, useAsync: true))
        {
            while (true)
            {
                int read = await body.ReadAsync(buffer.AsMemory(0, buffer.Length), ct);
                if (read == 0)
                    break;

                if (writtenTotal + read > expectedFileSize)
                {
                    return new ChunkAppendResult(true, false, true, currentLen, writtenTotal);
                }

                await fs.WriteAsync(buffer.AsMemory(0, read), ct);
                writtenTotal += read;
            }
            await fs.FlushAsync(ct);
        }

        using (var conn = _db.OpenConnection())
        {
            using var cmd = conn.CreateCommand();
            cmd.CommandText = "UPDATE upload_sessions SET received_bytes = $bytes, updated_at = $now WHERE upload_id = $id;";
            cmd.Parameters.AddWithValue("$bytes", writtenTotal);
            cmd.Parameters.AddWithValue("$now", DateTime.UtcNow.ToString("O"));
            cmd.Parameters.AddWithValue("$id", uploadId);
            cmd.ExecuteNonQuery();
        }

        return new ChunkAppendResult(true, false, false, writtenTotal, writtenTotal);
    }

    public async Task<CompleteUploadResult> CompleteUploadAsync(
        string uploadId,
        Stream? suppliedThumbStream,
        string? suppliedThumbContentType,
        CancellationToken ct)
    {
        UploadSession? session;
        using (var conn = _db.OpenConnection())
        {
            session = ReadSession(conn, uploadId);
        }

        if (session is null)
            return new CompleteUploadResult(false, "Upload session không tồn tại.", null);

        var storageRoot = string.IsNullOrWhiteSpace(session.StorageRoot) ? _storage.VaultPath : session.StorageRoot;
        var partPath = GetPartPath(uploadId, storageRoot);
        if (!File.Exists(partPath))
            return new CompleteUploadResult(false, "File tạm không tồn tại.", null);

        var actualSize = new FileInfo(partPath).Length;
        if (actualSize != session.FileSize)
            return new CompleteUploadResult(false, $"Thiếu dữ liệu: nhận {actualSize}/{session.FileSize} bytes.", null);

        var computedSha = await ComputeFileSha256Async(partPath, ct);
        if (!string.Equals(computedSha, session.Sha256, StringComparison.OrdinalIgnoreCase))
        {
            CleanupSession(uploadId, partPath);
            return new CompleteUploadResult(false, "SHA-256 không khớp, file bị lỗi khi truyền.", null);
        }

        // Handle deduplication race if another session finished with same hash first
        using (var conn = _db.OpenConnection())
        {
            var existing = ReadMediaBySha(conn, session.Sha256);
            if (existing is not null)
            {
                CleanupSession(uploadId, partPath);
                return new CompleteUploadResult(true, null, existing);
            }
        }

        var mediaType = session.MimeType.StartsWith("video/", StringComparison.OrdinalIgnoreCase)
            ? "video"
            : session.MimeType.StartsWith("image/", StringComparison.OrdinalIgnoreCase)
                ? "image"
                : "file";

        var (takenAt, width, height) = mediaType == "file"
            ? (ParseClientDateOrNow(session.TakenAt), (int?)null, (int?)null)
            : ExtractMetadata(partPath, session.TakenAt);

        var ext = ResolveExtension(session.FileName, session.MimeType);
        var rootFolder = mediaType == "file" ? "files" : "originals";
        var relDir = $"{rootFolder}/{takenAt:yyyy}/{takenAt:MM}";
        var fullDir = _storage.ResolvePath(storageRoot, relDir);
        System.IO.Directory.CreateDirectory(fullDir);

        var baseName = mediaType == "file"
            ? $"{SanitizeFileStem(session.FileName)}_{session.Sha256[..8]}"
            : $"{takenAt:yyyyMMdd_HHmmss}_{session.Sha256[..8]}";
        var targetName = $"{baseName}{ext}";
        var relPath = $"{relDir}/{targetName}";
        var targetPath = _storage.ResolvePath(storageRoot, relPath);
        int suffix = 1;
        while (File.Exists(targetPath))
        {
            targetName = $"{baseName}_{suffix}{ext}";
            relPath = $"{relDir}/{targetName}";
            targetPath = _storage.ResolvePath(storageRoot, relPath);
            suffix++;
        }

        File.Move(partPath, targetPath);
        try
        {
            File.SetLastWriteTimeUtc(targetPath, takenAt);
        }
        catch
        {
            // Non-fatal
        }

        string? thumbRel = null;
        if (suppliedThumbStream is not null)
        {
            thumbRel = await SaveSuppliedThumbAsync(suppliedThumbStream, suppliedThumbContentType, takenAt, session.Sha256, storageRoot, ct);
        }

        var now = DateTime.UtcNow.ToString("O");
        long mediaId;
        using (var conn = _db.OpenConnection())
        {
            using var tx = conn.BeginTransaction();

            using (var ins = conn.CreateCommand())
            {
                ins.Transaction = tx;
                ins.CommandText = """
                    INSERT INTO media_items
                        (sha256, file_name, relative_path, thumb_path, mime_type, media_type, file_size, width, height, taken_at, uploaded_at, album_name, device_name, storage_root)
                    VALUES
                        ($sha, $name, $rel, $thumb, $mime, $mtype, $size, $w, $h, $taken, $uploaded, $album, $device, $root);
                    SELECT last_insert_rowid();
                    """;
                ins.Parameters.AddWithValue("$sha", session.Sha256);
                ins.Parameters.AddWithValue("$name", session.FileName);
                ins.Parameters.AddWithValue("$rel", relPath);
                ins.Parameters.AddWithValue("$thumb", (object?)thumbRel ?? DBNull.Value);
                ins.Parameters.AddWithValue("$mime", session.MimeType);
                ins.Parameters.AddWithValue("$mtype", mediaType);
                ins.Parameters.AddWithValue("$size", session.FileSize);
                ins.Parameters.AddWithValue("$w", (object?)width ?? DBNull.Value);
                ins.Parameters.AddWithValue("$h", (object?)height ?? DBNull.Value);
                ins.Parameters.AddWithValue("$taken", takenAt.ToString("O"));
                ins.Parameters.AddWithValue("$uploaded", now);
                ins.Parameters.AddWithValue("$album", (object?)session.AlbumName ?? DBNull.Value);
                ins.Parameters.AddWithValue("$device", (object?)session.DeviceName ?? DBNull.Value);
                ins.Parameters.AddWithValue("$root", storageRoot);
                mediaId = Convert.ToInt64(ins.ExecuteScalar());
            }

            using (var del = conn.CreateCommand())
            {
                del.Transaction = tx;
                del.CommandText = "DELETE FROM upload_sessions WHERE upload_id = $id;";
                del.Parameters.AddWithValue("$id", uploadId);
                del.ExecuteNonQuery();
            }

            tx.Commit();
        }

        if (mediaType == "image" && string.IsNullOrEmpty(thumbRel))
        {
            _thumbQueue.Enqueue(mediaId);
        }

        var item = new MediaItem(
            mediaId,
            session.Sha256,
            session.FileName,
            relPath,
            thumbRel,
            session.MimeType,
            mediaType,
            session.FileSize,
            width,
            height,
            takenAt.ToString("O"),
            now,
            session.AlbumName,
            session.DeviceName,
            false,
            null,
            storageRoot);

        return new CompleteUploadResult(true, null, item);
    }

    public bool AbortUpload(string uploadId)
    {
        string? root = null;
        using (var conn = _db.OpenConnection())
        {
            root = ReadSession(conn, uploadId)?.StorageRoot;
        }
        var partPath = GetPartPath(uploadId, root ?? _storage.VaultPath);
        return CleanupSession(uploadId, partPath);
    }

    private bool CleanupSession(string uploadId, string partPath)
    {
        try
        {
            if (File.Exists(partPath))
                File.Delete(partPath);
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "Could not delete staging file {PartPath}", partPath);
        }

        using var conn = _db.OpenConnection();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "DELETE FROM upload_sessions WHERE upload_id = $id;";
        cmd.Parameters.AddWithValue("$id", uploadId);
        return cmd.ExecuteNonQuery() > 0;
    }

    private string GetPartPath(string uploadId, string? storageRoot = null)
    {
        var safeId = new string(uploadId.Where(char.IsLetterOrDigit).ToArray());
        var root = string.IsNullOrWhiteSpace(storageRoot) ? _storage.VaultPath : storageRoot;
        return Path.Combine(root, "staging", $"{safeId}.part");
    }

    private static async Task<string> ComputeFileSha256Async(string filePath, CancellationToken ct)
    {
        using var sha = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        var buffer = new byte[StreamBufferSize];
        await using var fs = new FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.Read, StreamBufferSize, useAsync: true);
        while (true)
        {
            int read = await fs.ReadAsync(buffer.AsMemory(0, buffer.Length), ct);
            if (read == 0)
                break;
            sha.AppendData(buffer, 0, read);
        }
        return Convert.ToHexString(sha.GetHashAndReset()).ToLowerInvariant();
    }

    private async Task<string?> SaveSuppliedThumbAsync(
        Stream stream,
        string? contentType,
        DateTime takenAt,
        string sha256,
        string storageRoot,
        CancellationToken ct)
    {
        using var ms = new MemoryStream();
        var buffer = new byte[16384];
        int total = 0;
        while (total < MaxClientThumbBytes)
        {
            int read = await stream.ReadAsync(buffer.AsMemory(0, Math.Min(buffer.Length, MaxClientThumbBytes - total + 1)), ct);
            if (read == 0)
                break;
            total += read;
            if (total > MaxClientThumbBytes)
                return null;
            ms.Write(buffer, 0, read);
        }

        if (ms.Length == 0)
            return null;

        var ext = contentType?.Contains("webp", StringComparison.OrdinalIgnoreCase) == true ? ".webp" : ".jpg";
        var thumbRel = $"thumbs/{takenAt:yyyy}/{takenAt:MM}/{sha256[..16]}{ext}";
        var thumbFull = _storage.ResolvePath(storageRoot, thumbRel);
        System.IO.Directory.CreateDirectory(Path.GetDirectoryName(thumbFull)!);
        await File.WriteAllBytesAsync(thumbFull, ms.ToArray(), ct);
        return thumbRel;
    }

    private static (DateTime TakenAt, int? Width, int? Height) ExtractMetadata(string filePath, string? clientTakenAt)
    {
        DateTime? taken = null;
        int? width = null;
        int? height = null;

        try
        {
            var directories = ImageMetadataReader.ReadMetadata(filePath);
            var subIfd = directories.OfType<ExifSubIfdDirectory>().FirstOrDefault();
            if (subIfd is not null && subIfd.TryGetDateTime(ExifDirectoryBase.TagDateTimeOriginal, out var exifDate))
            {
                taken = DateTime.SpecifyKind(exifDate, DateTimeKind.Local).ToUniversalTime();
            }

            if (taken is null)
            {
                var qtMovie = directories.OfType<QuickTimeMovieHeaderDirectory>().FirstOrDefault();
                if (qtMovie is not null && qtMovie.TryGetDateTime(QuickTimeMovieHeaderDirectory.TagCreated, out var qtDate) && qtDate.Year > 1990)
                {
                    taken = DateTime.SpecifyKind(qtDate, DateTimeKind.Utc);
                }
            }

            if (subIfd is not null)
            {
                if (subIfd.TryGetInt32(ExifDirectoryBase.TagExifImageWidth, out var w) && w > 0) width = w;
                if (subIfd.TryGetInt32(ExifDirectoryBase.TagExifImageHeight, out var h) && h > 0) height = h;
            }
        }
        catch
        {
            // Ignore unreadable metadata (e.g. PNG/WebP/partial MP4 headers)
        }

        if (taken is null && !string.IsNullOrWhiteSpace(clientTakenAt) &&
            DateTimeOffset.TryParse(clientTakenAt, out var parsed))
        {
            taken = parsed.UtcDateTime;
        }

        return (taken ?? DateTime.UtcNow, width, height);
    }

    private static DateTime ParseClientDateOrNow(string? clientTakenAt)
    {
        if (!string.IsNullOrWhiteSpace(clientTakenAt) &&
            DateTimeOffset.TryParse(clientTakenAt, out var parsed))
        {
            return parsed.UtcDateTime;
        }
        return DateTime.UtcNow;
    }

    private static string SanitizeFileStem(string fileName)
    {
        var stem = Path.GetFileNameWithoutExtension(fileName);
        if (string.IsNullOrWhiteSpace(stem))
            return "file";

        var invalid = Path.GetInvalidFileNameChars().ToHashSet();
        var cleanChars = stem
            .Select(c => invalid.Contains(c) || char.IsControl(c) ? '_' : c)
            .ToArray();
        var clean = new string(cleanChars).Trim(' ', '.', '_');
        if (string.IsNullOrEmpty(clean))
            return "file";
        return clean.Length > 60 ? clean[..60] : clean;
    }

    private static string InferMimeType(string fileName, string? clientMime)
    {
        if (!string.IsNullOrWhiteSpace(clientMime) &&
            clientMime.Contains('/') &&
            !string.Equals(clientMime.Trim(), "application/octet-stream", StringComparison.OrdinalIgnoreCase))
        {
            return clientMime.Trim().ToLowerInvariant();
        }

        var ext = Path.GetExtension(fileName).ToLowerInvariant();
        return ext switch
        {
            ".jpg" or ".jpeg" => "image/jpeg",
            ".png" => "image/png",
            ".webp" => "image/webp",
            ".gif" => "image/gif",
            ".heic" => "image/heic",
            ".heif" => "image/heif",
            ".dng" => "image/x-adobe-dng",
            ".mp4" => "video/mp4",
            ".mov" => "video/quicktime",
            ".mkv" => "video/x-matroska",
            ".webm" => "video/webm",
            ".3gp" => "video/3gpp",
            ".pdf" => "application/pdf",
            ".zip" => "application/zip",
            ".rar" => "application/vnd.rar",
            ".7z" => "application/x-7z-compressed",
            ".tar" => "application/x-tar",
            ".gz" => "application/gzip",
            ".doc" => "application/msword",
            ".docx" => "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
            ".xls" => "application/vnd.ms-excel",
            ".xlsx" => "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            ".ppt" => "application/vnd.ms-powerpoint",
            ".pptx" => "application/vnd.openxmlformats-officedocument.presentationml.presentation",
            ".txt" or ".log" => "text/plain",
            ".csv" => "text/csv",
            ".json" => "application/json",
            ".xml" => "application/xml",
            ".md" => "text/markdown",
            ".mp3" => "audio/mpeg",
            ".wav" => "audio/wav",
            ".flac" => "audio/flac",
            ".m4a" => "audio/mp4",
            ".ogg" => "audio/ogg",
            ".apk" => "application/vnd.android.package-archive",
            ".exe" => "application/vnd.microsoft.portable-executable",
            ".iso" => "application/x-iso9660-image",
            _ => "application/octet-stream"
        };
    }

    private static string ResolveExtension(string fileName, string mimeType)
    {
        var ext = Path.GetExtension(fileName);
        if (!string.IsNullOrWhiteSpace(ext) && ext.Length <= 15)
        {
            var clean = new string(ext.Where(c => char.IsLetterOrDigit(c) || c == '.').ToArray());
            if (clean.StartsWith('.') && clean.Length >= 2)
                return clean.ToLowerInvariant();
        }

        return mimeType.ToLowerInvariant() switch
        {
            "image/jpeg" => ".jpg",
            "image/png" => ".png",
            "image/webp" => ".webp",
            "image/gif" => ".gif",
            "image/heic" => ".heic",
            "video/mp4" => ".mp4",
            "video/quicktime" => ".mov",
            "video/x-matroska" => ".mkv",
            "video/webm" => ".webm",
            "application/pdf" => ".pdf",
            "application/zip" => ".zip",
            _ => string.Empty
        };
    }

    private static UploadSession? ReadSession(Microsoft.Data.Sqlite.SqliteConnection conn, string uploadId)
    {
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT upload_id, sha256, file_name, file_size, mime_type, taken_at, album_name, device_name, received_bytes, created_at, updated_at, storage_root
            FROM upload_sessions
            WHERE upload_id = $id LIMIT 1;
            """;
        cmd.Parameters.AddWithValue("$id", uploadId);
        using var r = cmd.ExecuteReader();
        if (!r.Read())
            return null;

        return new UploadSession(
            r.GetString(0),
            r.GetString(1),
            r.GetString(2),
            r.GetInt64(3),
            r.GetString(4),
            r.IsDBNull(5) ? null : r.GetString(5),
            r.IsDBNull(6) ? null : r.GetString(6),
            r.IsDBNull(7) ? null : r.GetString(7),
            r.GetInt64(8),
            r.GetString(9),
            r.GetString(10),
            r.IsDBNull(11) ? null : r.GetString(11));
    }

    private static MediaItem? ReadMediaBySha(Microsoft.Data.Sqlite.SqliteConnection conn, string sha256)
    {
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT id, sha256, file_name, relative_path, thumb_path, mime_type, media_type, file_size, width, height, taken_at, uploaded_at, album_name, device_name, is_favorite, deleted_at, storage_root
            FROM media_items
            WHERE sha256 = $sha LIMIT 1;
            """;
        cmd.Parameters.AddWithValue("$sha", sha256);
        using var r = cmd.ExecuteReader();
        if (!r.Read())
            return null;

        return new MediaItem(
            r.GetInt64(0),
            r.GetString(1),
            r.GetString(2),
            r.GetString(3),
            r.IsDBNull(4) ? null : r.GetString(4),
            r.GetString(5),
            r.GetString(6),
            r.GetInt64(7),
            r.IsDBNull(8) ? null : r.GetInt32(8),
            r.IsDBNull(9) ? null : r.GetInt32(9),
            r.GetString(10),
            r.GetString(11),
            r.IsDBNull(12) ? null : r.GetString(12),
            r.IsDBNull(13) ? null : r.GetString(13),
            !r.IsDBNull(14) && r.GetInt64(14) != 0,
            r.IsDBNull(15) ? null : r.GetString(15),
            r.IsDBNull(16) ? null : r.GetString(16));
    }
}
