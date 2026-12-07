using Microsoft.AspNetCore.Http.Features;
using Microsoft.Extensions.Options;
using UpAnh.Server.Options;
using UpAnh.Server.Services;

namespace UpAnh.Server.Endpoints;

public sealed record SyncCheckRequest(List<string> Hashes);

public static class SyncEndpoints
{
    public static void MapSyncEndpoints(this WebApplication app)
    {
        app.MapPost("/api/sync/check", (SyncCheckRequest req, HttpContext ctx, StorageGuard storage, AuthService auth, UploadService uploads) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            var (existing, missing) = uploads.CheckHashes(req.Hashes ?? []);
            return Results.Ok(new { existing, missing });
        });

        app.MapPost("/api/uploads/init", (InitUploadRequest req, HttpContext ctx, StorageGuard storage, AuthService auth, UploadService uploads) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            try
            {
                var res = uploads.InitUpload(req);
                return Results.Ok(new
                {
                    alreadyExists = res.AlreadyExists,
                    uploadId = res.UploadId,
                    offset = res.Offset,
                    chunkSize = res.ChunkSize,
                    existingMediaId = res.ExistingMediaId
                });
            }
            catch (InsufficientStorageException ex)
            {
                return Results.Json(new { error = ex.Message }, statusCode: 507);
            }
            catch (ArgumentException ex)
            {
                return Results.BadRequest(new { error = ex.Message });
            }
        });

        app.MapPatch("/api/uploads/{uploadId}", async (
            string uploadId,
            HttpContext ctx,
            StorageGuard storage,
            AuthService auth,
            UploadService uploads,
            IOptions<UpAnhOptions> options,
            CancellationToken ct) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            var maxBodyFeature = ctx.Features.Get<IHttpMaxRequestBodySizeFeature>();
            if (maxBodyFeature is { IsReadOnly: false })
            {
                maxBodyFeature.MaxRequestBodySize = options.Value.MaxChunkSizeBytes;
            }

            if (!ctx.Request.Headers.TryGetValue("Upload-Offset", out var offsetHeader) ||
                !long.TryParse(offsetHeader.ToString(), out var offset) ||
                offset < 0)
            {
                return Results.BadRequest(new { error = "Thiếu hoặc sai header Upload-Offset." });
            }

            var res = await uploads.AppendChunkAsync(uploadId, offset, ctx.Request.Body, ct);
            if (!res.Found)
                return Results.NotFound(new { error = "Upload session không tồn tại." });
            if (res.TooLarge)
                return Results.Json(new { error = "Dữ liệu vượt quá kích thước khai báo." }, statusCode: 413);
            if (res.Conflict)
                return Results.Json(new { error = "Offset không khớp.", expectedOffset = res.ExpectedOffset }, statusCode: 409);

            return Results.Ok(new { offset = res.ReceivedBytes });
        });

        app.MapPost("/api/uploads/{uploadId}/complete", async (
            string uploadId,
            HttpContext ctx,
            StorageGuard storage,
            AuthService auth,
            UploadService uploads,
            CancellationToken ct) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            Stream? thumbStream = null;
            string? thumbContentType = null;
            if ((ctx.Request.ContentLength ?? 0) > 0 &&
                ctx.Request.ContentType?.StartsWith("image/", StringComparison.OrdinalIgnoreCase) == true)
            {
                thumbStream = ctx.Request.Body;
                thumbContentType = ctx.Request.ContentType;
            }

            var res = await uploads.CompleteUploadAsync(uploadId, thumbStream, thumbContentType, ct);
            if (!res.Success)
                return Results.BadRequest(new { error = res.Error });

            return Results.Ok(new { media = res.Media });
        });

        app.MapDelete("/api/uploads/{uploadId}", (string uploadId, HttpContext ctx, StorageGuard storage, AuthService auth, UploadService uploads) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAuthorized(ctx))
                return Results.Unauthorized();

            var deleted = uploads.AbortUpload(uploadId);
            return deleted ? Results.Ok(new { ok = true }) : Results.NotFound();
        });
    }
}
