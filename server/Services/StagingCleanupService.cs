using Microsoft.Extensions.Options;
using UpAnh.Server.Data;
using UpAnh.Server.Options;

namespace UpAnh.Server.Services;

public sealed class StagingCleanupService : BackgroundService
{
    private readonly UpAnhDb _db;
    private readonly StorageGuard _storage;
    private readonly UpAnhOptions _options;
    private readonly ILogger<StagingCleanupService> _logger;

    public StagingCleanupService(UpAnhDb db, StorageGuard storage, IOptions<UpAnhOptions> options, ILogger<StagingCleanupService> logger)
    {
        _db = db;
        _storage = storage;
        _options = options.Value;
        _logger = logger;
    }

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        await Task.Delay(TimeSpan.FromSeconds(15), stoppingToken);

        while (!stoppingToken.IsCancellationRequested)
        {
            try
            {
                CleanupOnce();
            }
            catch (Exception ex)
            {
                _logger.LogWarning(ex, "Staging cleanup error");
            }

            await Task.Delay(TimeSpan.FromHours(6), stoppingToken);
        }
    }

    private void CleanupOnce()
    {
        if (!_storage.EnsureOnline())
            return;

        var cutoff = DateTime.UtcNow.AddHours(-_options.StagingTtlHours).ToString("O");
        var expired = new List<(string Id, string? Root)>();

        using (var conn = _db.OpenConnection())
        {
            using (var sel = conn.CreateCommand())
            {
                sel.CommandText = "SELECT upload_id, storage_root FROM upload_sessions WHERE updated_at < $cutoff;";
                sel.Parameters.AddWithValue("$cutoff", cutoff);
                using var r = sel.ExecuteReader();
                while (r.Read())
                    expired.Add((r.GetString(0), r.IsDBNull(1) ? null : r.GetString(1)));
            }

            if (expired.Count > 0)
            {
                using var del = conn.CreateCommand();
                del.CommandText = "DELETE FROM upload_sessions WHERE updated_at < $cutoff;";
                del.Parameters.AddWithValue("$cutoff", cutoff);
                del.ExecuteNonQuery();
            }
        }

        foreach (var (id, root) in expired)
        {
            var baseRoot = string.IsNullOrWhiteSpace(root) ? _storage.VaultPath : root;
            var partPath = Path.Combine(baseRoot, "staging", $"{id}.part");
            if (File.Exists(partPath))
            {
                File.Delete(partPath);
            }
        }
    }
}
