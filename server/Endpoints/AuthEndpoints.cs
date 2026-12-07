using UpAnh.Server.Services;

namespace UpAnh.Server.Endpoints;

public sealed record LoginRequest(string Password);

public static class AuthEndpoints
{
    public static void MapAuthEndpoints(this WebApplication app)
    {
        app.MapGet("/api/health", (StorageGuard storage) =>
        {
            var online = storage.IsOnline();
            return Results.Ok(new
            {
                ok = true,
                storageOnline = online,
                vaultPath = storage.VaultPath,
                timestamp = DateTime.UtcNow.ToString("O")
            });
        });

        app.MapGet("/api/auth/me", (HttpContext ctx, AuthService auth, StorageGuard storage) =>
        {
            var online = storage.IsOnline();
            var isAdmin = auth.IsAdmin(ctx);
            var isAuthorized = isAdmin || (online && auth.IsAuthorized(ctx));
            return Results.Ok(new
            {
                authenticated = isAuthorized,
                isAdmin,
                storageOnline = online,
                vaultPath = storage.VaultPath
            });
        });

        app.MapPost("/api/auth/login", (LoginRequest req, HttpContext ctx, AuthService auth) =>
        {
            if (string.IsNullOrEmpty(req.Password) || !auth.VerifyAdminPassword(req.Password))
                return Results.Json(new { error = "Mật khẩu không đúng." }, statusCode: 401);

            auth.SetSessionCookie(ctx);
            return Results.Ok(new { ok = true });
        });

        app.MapPost("/api/auth/logout", (HttpContext ctx, AuthService auth) =>
        {
            auth.ClearSessionCookie(ctx);
            return Results.Ok(new { ok = true });
        });
    }
}
