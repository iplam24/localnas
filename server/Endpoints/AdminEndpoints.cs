using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text.Json;
using QRCoder;
using UpAnh.Server.Data;
using UpAnh.Server.Services;

namespace UpAnh.Server.Endpoints;

public sealed record CreateTokenRequest(string Name);
public sealed record PairingQrRequest(string ServerUrl, string? DeviceName);
public sealed record ChangePasswordRequest(string CurrentPassword, string NewPassword);
public sealed record SwitchVaultRequest(string VaultPath, bool CopyAuth = true);
public sealed record SetVaultPoolRequest(List<string> VaultPaths, int MinFreeSpaceGb = 2, bool CopyAuth = true);

internal sealed record NetworkInfoResult(
    string RecommendedUrl,
    string? TailscaleIp,
    string? TailscaleUrl,
    List<string> LanIps,
    List<string> LanUrls,
    int Port
);

public static class AdminEndpoints
{
    public static void MapAdminEndpoints(this WebApplication app)
    {
        app.MapGet("/api/admin/drives", (HttpContext ctx, StorageGuard storage, AuthService auth) =>
        {
            if (!auth.IsAdmin(ctx))
                return Results.Unauthorized();

            return Results.Ok(new
            {
                currentVaultPath = storage.VaultPath,
                vaultPaths = storage.VaultPaths,
                minFreeSpaceGb = storage.MinFreeSpaceGb,
                activeWriteVault = storage.SelectWritableVault(0),
                poolDrives = storage.GetPoolStatuses(),
                storageOnline = storage.IsOnline(),
                drives = storage.ListDrives()
            });
        });

        app.MapPost("/api/admin/vault-pool", (SetVaultPoolRequest req, HttpContext ctx, StorageGuard storage, UpAnhDb db, AuthService auth) =>
        {
            if (!auth.IsAdmin(ctx))
                return Results.Unauthorized();

            var oldPrimaryDb = storage.IsOnline() ? storage.DbPath : null;
            try
            {
                storage.SetVaultPool(req.VaultPaths ?? [], req.MinFreeSpaceGb);
                if (!string.Equals(oldPrimaryDb, storage.DbPath, StringComparison.OrdinalIgnoreCase) ||
                    !File.Exists(storage.DbPath))
                {
                    db.ResetForVaultSwitch();
                    auth.ClearCaches();
                    db.EnsureInitialized();
                    if (req.CopyAuth && !string.IsNullOrEmpty(oldPrimaryDb))
                    {
                        db.CopyAuthTablesFrom(oldPrimaryDb);
                    }
                }
                auth.SetSessionCookie(ctx);
                return Results.Ok(new
                {
                    ok = true,
                    vaultPath = storage.VaultPath,
                    vaultPaths = storage.VaultPaths,
                    minFreeSpaceGb = storage.MinFreeSpaceGb,
                    activeWriteVault = storage.SelectWritableVault(0),
                    poolDrives = storage.GetPoolStatuses(),
                    storageOnline = storage.IsOnline()
                });
            }
            catch (UnauthorizedAccessException ex)
            {
                var target = ex.Data["TargetPath"]?.ToString() ?? string.Join(", ", req.VaultPaths ?? []);
                return Results.Json(new
                {
                    error = $"IIS chưa có quyền ghi vào \"{target}\". Hãy mở PowerShell (Admin) chạy: icacls \"{target}\" /grant \"IIS AppPool\\UPANH:(OI)(CI)M\" /T"
                }, statusCode: 403);
            }
            catch (Exception ex) when (ex is ArgumentException or IOException)
            {
                return Results.BadRequest(new { error = ex.Message });
            }
        });

        app.MapPost("/api/admin/vault", (SwitchVaultRequest req, HttpContext ctx, StorageGuard storage, UpAnhDb db, AuthService auth) =>
        {
            if (!auth.IsAdmin(ctx))
                return Results.Unauthorized();

            var oldDbPath = storage.IsOnline() ? storage.DbPath : null;
            try
            {
                storage.SwitchVaultPath(req.VaultPath ?? string.Empty);
                db.ResetForVaultSwitch();
                auth.ClearCaches();
                db.EnsureInitialized();
                if (req.CopyAuth && !string.IsNullOrEmpty(oldDbPath))
                {
                    db.CopyAuthTablesFrom(oldDbPath);
                }
                auth.SetSessionCookie(ctx);
                return Results.Ok(new
                {
                    ok = true,
                    vaultPath = storage.VaultPath,
                    storageOnline = storage.IsOnline()
                });
            }
            catch (UnauthorizedAccessException)
            {
                var target = (req.VaultPath ?? string.Empty).Trim();
                return Results.Json(new
                {
                    error = $"IIS chưa có quyền ghi vào \"{target}\". Nếu bạn dùng thư mục ngoài quyền mặc định, hãy mở PowerShell (Admin) chạy: icacls \"{target}\" /grant \"IIS AppPool\\UPANH:(OI)(CI)M\" /T"
                }, statusCode: 403);
            }
            catch (Exception ex) when (ex is ArgumentException or IOException)
            {
                return Results.BadRequest(new { error = ex.Message });
            }
        });

        app.MapGet("/api/admin/network-info", (HttpContext ctx, AuthService auth) =>
        {
            if (!auth.IsAdmin(ctx))
                return Results.Unauthorized();

            var info = DetectNetworkInfo(ctx);
            return Results.Ok(new
            {
                recommendedUrl = info.RecommendedUrl,
                tailscaleIp = info.TailscaleIp,
                tailscaleUrl = info.TailscaleUrl,
                lanIps = info.LanIps,
                lanUrls = info.LanUrls,
                port = info.Port
            });
        });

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
            var autoDetectedTailscale = false;

            if (IsLocalhostOrEmpty(cleanUrl))
            {
                var net = DetectNetworkInfo(ctx);
                cleanUrl = net.RecommendedUrl;
                autoDetectedTailscale = !string.IsNullOrEmpty(net.TailscaleUrl) &&
                    string.Equals(cleanUrl, net.TailscaleUrl, StringComparison.OrdinalIgnoreCase);
            }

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
                autoDetectedTailscale,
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

    private static bool IsLocalhostOrEmpty(string url)
    {
        if (string.IsNullOrWhiteSpace(url))
            return true;

        if (!Uri.TryCreate(url, UriKind.Absolute, out var uri))
            return false;

        var host = uri.Host.ToLowerInvariant();
        return host is "localhost" or "127.0.0.1" or "::1" or "0.0.0.0";
    }

    private static NetworkInfoResult DetectNetworkInfo(HttpContext ctx)
    {
        var scheme = string.IsNullOrEmpty(ctx.Request.Scheme) ? "http" : ctx.Request.Scheme;
        var port = ctx.Request.Host.Port ?? (ctx.Connection.LocalPort > 0 ? ctx.Connection.LocalPort : (scheme == "https" ? 443 : 80));
        var portSuffix = (scheme == "http" && port == 80) || (scheme == "https" && port == 443) ? string.Empty : $":{port}";

        string? tailscaleIp = null;
        var lanIps = new List<string>();

        try
        {
            foreach (var nic in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (nic.OperationalStatus != OperationalStatus.Up ||
                    nic.NetworkInterfaceType == NetworkInterfaceType.Loopback)
                {
                    continue;
                }

                var nicIsTailscale = nic.Name.Contains("Tailscale", StringComparison.OrdinalIgnoreCase) ||
                                     nic.Description.Contains("Tailscale", StringComparison.OrdinalIgnoreCase);

                foreach (var uni in nic.GetIPProperties().UnicastAddresses)
                {
                    if (uni.Address.AddressFamily != AddressFamily.InterNetwork)
                        continue;

                    var bytes = uni.Address.GetAddressBytes();
                    if (bytes.Length != 4)
                        continue;

                    var ipStr = uni.Address.ToString();
                    var isCgnat = bytes[0] == 100 && bytes[1] >= 64 && bytes[1] <= 127;

                    if (nicIsTailscale || isCgnat)
                    {
                        tailscaleIp ??= ipStr;
                    }
                    else if (IsPrivateLan(bytes))
                    {
                        if (!lanIps.Contains(ipStr))
                            lanIps.Add(ipStr);
                    }
                }
            }
        }
        catch
        {
            // Fallback gracefully to request host
        }

        var tailscaleUrl = tailscaleIp is not null ? $"{scheme}://{tailscaleIp}{portSuffix}" : null;
        var lanUrls = lanIps.Select(ip => $"{scheme}://{ip}{portSuffix}").ToList();
        var recommended = tailscaleUrl ?? lanUrls.FirstOrDefault() ?? $"{scheme}://{ctx.Request.Host}";

        return new NetworkInfoResult(recommended, tailscaleIp, tailscaleUrl, lanIps, lanUrls, port);
    }

    private static bool IsPrivateLan(byte[] b)
    {
        if (b[0] == 192 && b[1] == 168) return true;
        if (b[0] == 10) return true;
        if (b[0] == 172 && b[1] >= 16 && b[1] <= 31) return true;
        return false;
    }
}
