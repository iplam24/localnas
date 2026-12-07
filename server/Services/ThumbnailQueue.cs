using System.Threading.Channels;
using Microsoft.Extensions.Options;
using SixLabors.ImageSharp;
using SixLabors.ImageSharp.Formats.Webp;
using SixLabors.ImageSharp.Processing;
using UpAnh.Server.Data;
using UpAnh.Server.Options;

namespace UpAnh.Server.Services;

public sealed class ThumbnailQueue : BackgroundService
{
    private readonly Channel<long> _channel = Channel.CreateBounded<long>(new BoundedChannelOptions(1000)
    {
        SingleReader = true,
        SingleWriter = false,
        FullMode = BoundedChannelFullMode.DropWrite
    });

    private readonly UpAnhDb _db;
    private readonly StorageGuard _storage;
    private readonly UpAnhOptions _options;
    private readonly ILogger<ThumbnailQueue> _logger;

    public ThumbnailQueue(UpAnhDb db, StorageGuard storage, IOptions<UpAnhOptions> options, ILogger<ThumbnailQueue> logger)
    {
        _db = db;
        _storage = storage;
        _options = options.Value;
        _logger = logger;
    }

    public bool Enqueue(long mediaId)
    {
        return _channel.Writer.TryWrite(mediaId);
    }

    public int EnqueueMissingThumbs()
    {
        if (!_storage.EnsureOnline())
            return 0;

        using var conn = _db.OpenConnection();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT id FROM media_items WHERE media_type = 'image' AND (thumb_path IS NULL OR thumb_path = '') ORDER BY id DESC;";
        using var reader = cmd.ExecuteReader();
        int count = 0;
        while (reader.Read())
        {
            if (Enqueue(reader.GetInt64(0)))
                count++;
        }
        return count;
    }

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        await foreach (var mediaId in _channel.Reader.ReadAllAsync(stoppingToken))
        {
            try
            {
                await ProcessOneAsync(mediaId, stoppingToken);
            }
            catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested)
            {
                break;
            }
            catch (Exception ex)
            {
                _logger.LogWarning(ex, "Failed to generate thumbnail for media {MediaId}", mediaId);
            }
        }
    }

    private async Task ProcessOneAsync(long mediaId, CancellationToken ct)
    {
        if (!_storage.EnsureOnline())
            return;

        string? sha256;
        string? relPath;
        string? mediaType;
        string? existingThumb;
        string? takenAtStr;
        string? storageRoot;

        using (var conn = _db.OpenConnection())
        {
            using var cmd = conn.CreateCommand();
            cmd.CommandText = "SELECT sha256, relative_path, media_type, thumb_path, taken_at, storage_root FROM media_items WHERE id = $id LIMIT 1;";
            cmd.Parameters.AddWithValue("$id", mediaId);
            using var reader = cmd.ExecuteReader();
            if (!reader.Read())
                return;

            sha256 = reader.GetString(0);
            relPath = reader.GetString(1);
            mediaType = reader.GetString(2);
            existingThumb = reader.IsDBNull(3) ? null : reader.GetString(3);
            takenAtStr = reader.GetString(4);
            storageRoot = reader.IsDBNull(5) ? null : reader.GetString(5);
        }

        if (mediaType != "image" || !string.IsNullOrEmpty(existingThumb))
            return;

        var sourcePath = _storage.ResolvePath(storageRoot, relPath);
        if (!File.Exists(sourcePath))
            return;

        var takenAt = DateTime.TryParse(takenAtStr, out var dt) ? dt.ToUniversalTime() : DateTime.UtcNow;
        var thumbRel = $"thumbs/{takenAt:yyyy}/{takenAt:MM}/{sha256[..16]}.webp";
        var thumbFull = _storage.ResolvePath(storageRoot, thumbRel);
        Directory.CreateDirectory(Path.GetDirectoryName(thumbFull)!);

        int width;
        int height;

        using (var image = await Image.LoadAsync(sourcePath, ct))
        {
            image.Mutate(x => x.AutoOrient());
            width = image.Width;
            height = image.Height;

            image.Mutate(x => x.Resize(new ResizeOptions
            {
                Mode = ResizeMode.Max,
                Size = new Size(_options.ThumbnailMaxWidth, _options.ThumbnailMaxWidth)
            }));

            var encoder = new WebpEncoder
            {
                Quality = _options.ThumbnailQuality,
                FileFormat = WebpFileFormatType.Lossy
            };
            await image.SaveAsWebpAsync(thumbFull, encoder, ct);
        }

        using (var conn = _db.OpenConnection())
        {
            using var cmd = conn.CreateCommand();
            cmd.CommandText = """
                UPDATE media_items
                SET thumb_path = $thumb,
                    width = COALESCE(width, $w),
                    height = COALESCE(height, $h)
                WHERE id = $id;
                """;
            cmd.Parameters.AddWithValue("$thumb", thumbRel);
            cmd.Parameters.AddWithValue("$w", width);
            cmd.Parameters.AddWithValue("$h", height);
            cmd.Parameters.AddWithValue("$id", mediaId);
            cmd.ExecuteNonQuery();
        }
    }
}
