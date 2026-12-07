using System.Text.Json;
using QRCoder;
using UpAnh.Server.Services;

namespace UpAnh.Server.Endpoints;

public sealed record CreateTokenRequest(string Name);
public sealed record PairingQrRequest(string ServerUrl, string? DeviceName);
public sealed record ChangePasswordRequest(string CurrentPassword, string NewPassword);

public static class AdminEndpoints
{
    public static void MapAdminEndpoints(this WebApplication app)
    {
        app.MapGet("/api/admin/tokens", (HttpContext ctx, StorageGuard storage, AuthService auth) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAdmin(ctx))
                return Results.Unauthorized();

            return Results.Ok(new { tokens = auth.ListDeviceTokens() });
        });

        app.MapPost("/api/admin/tokens", (CreateTokenRequest req, HttpContext ctx, StorageGuard storage, AuthService auth) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAdmin(ctx))
                return Results.Unauthorized();

            var (info, rawToken) = auth.CreateDeviceToken(req.Name);
            return Results.Ok(new
            {
                info.Id,
                info.Name,
                info.TokenPrefix,
                info.CreatedAt,
                token = rawToken
            });
        });

        app.MapDelete("/api/admin/tokens/{id:long}", (long id, HttpContext ctx, StorageGuard storage, AuthService auth) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAdmin(ctx))
                return Results.Unauthorized();

            return auth.DeleteDeviceToken(id) ? Results.Ok(new { ok = true }) : Results.NotFound();
        });

        app.MapPost("/api/admin/pairing-qr", (PairingQrRequest req, HttpContext ctx, StorageGuard storage, AuthService auth) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAdmin(ctx))
                return Results.Unauthorized();

            var cleanUrl = (req.ServerUrl ?? string.Empty).Trim().TrimEnd('/');
            if (string.IsNullOrWhiteSpace(cleanUrl) ||
                (!cleanUrl.StartsWith("http://", StringComparison.OrdinalIgnoreCase) &&
                 !cleanUrl.StartsWith("https://", StringComparison.OrdinalIgnoreCase)))
            {
                return Results.BadRequest(new { error = "URL server phải bắt đầu bằng http:// hoặc https://" });
            }

            var deviceName = string.IsNullOrWhiteSpace(req.DeviceName)
                ? $"Android {DateTime.Now:dd/MM HH:mm}"
                : req.DeviceName.Trim();

            var (info, rawToken) = auth.CreateDeviceToken(deviceName);
            var payloadJson = JsonSerializer.Serialize(new { url = cleanUrl, token = rawToken });

            using var qrGenerator = new QRCodeGenerator();
            using var qrData = qrGenerator.CreateQrCode(payloadJson, QRCodeGenerator.ECCLevel.M);
            var qrCode = new PngByteQRCode(qrData);
            var pngBytes = qrCode.GetGraphic(8);
            var dataUri = $"data:image/png;base64,{Convert.ToBase64String(pngBytes)}";

            return Results.Ok(new
            {
                qrDataUri = dataUri,
                serverUrl = cleanUrl,
                token = rawToken,
                tokenId = info.Id,
                deviceName = info.Name
            });
        });

        app.MapPost("/api/admin/password", (ChangePasswordRequest req, HttpContext ctx, StorageGuard storage, AuthService auth) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAdmin(ctx))
                return Results.Unauthorized();

            try
            {
                var ok = auth.ChangeAdminPassword(req.CurrentPassword ?? string.Empty, req.NewPassword ?? string.Empty);
                if (!ok)
                    return Results.BadRequest(new { error = "Mật khẩu hiện tại không đúng." });

                return Results.Ok(new { ok = true });
            }
            catch (ArgumentException ex)
            {
                return Results.BadRequest(new { error = ex.Message });
            }
        });

        app.MapPost("/api/admin/rebuild-thumbs", (HttpContext ctx, StorageGuard storage, AuthService auth, ThumbnailQueue thumbQueue) =>
        {
            if (!storage.EnsureOnline())
                return Results.Json(new { error = "Storage offline: vault marker missing" }, statusCode: 503);
            if (!auth.IsAdmin(ctx))
                return Results.Unauthorized();

            var queued = thumbQueue.EnqueueMissingThumbs();
            return Results.Ok(new { queued });
        });
    }
}
