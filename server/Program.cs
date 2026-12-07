using UpAnh.Server.Data;
using UpAnh.Server.Endpoints;
using UpAnh.Server.Options;
using UpAnh.Server.Services;

var builder = WebApplication.CreateBuilder(args);

builder.Services.Configure<UpAnhOptions>(builder.Configuration.GetSection(UpAnhOptions.SectionName));
var maxChunk = builder.Configuration.GetValue<int?>("UpAnh:MaxChunkSizeBytes") ?? (32 * 1024 * 1024);

builder.WebHost.ConfigureKestrel(options =>
{
    options.Limits.MaxRequestBodySize = maxChunk;
});

builder.Services.Configure<IISServerOptions>(options =>
{
    options.MaxRequestBodySize = maxChunk;
});

builder.Services.AddSingleton<StorageGuard>();
builder.Services.AddSingleton<UpAnhDb>();
builder.Services.AddSingleton<AuthService>();
builder.Services.AddSingleton<ShareService>();
builder.Services.AddSingleton<PublicTunnelService>();
builder.Services.AddHostedService(sp => sp.GetRequiredService<PublicTunnelService>());
builder.Services.AddSingleton<ThumbnailQueue>();
builder.Services.AddHostedService(sp => sp.GetRequiredService<ThumbnailQueue>());
builder.Services.AddSingleton<UploadService>();
builder.Services.AddHostedService<StagingCleanupService>();

var app = builder.Build();

var storage = app.Services.GetRequiredService<StorageGuard>();
storage.InitializeIfConfigured();
if (storage.IsOnline())
{
    app.Services.GetRequiredService<UpAnhDb>().EnsureInitialized();
}

app.Use(async (ctx, next) =>
{
    var tunnel = ctx.RequestServices.GetRequiredService<PublicTunnelService>();
    var isPublicTunnelRequest =
        ctx.Request.Headers.ContainsKey("CF-Connecting-IP") ||
        ctx.Request.Host.Host.EndsWith(".trycloudflare.com", StringComparison.OrdinalIgnoreCase);

    if (isPublicTunnelRequest && tunnel.ShareOnly)
    {
        var p = ctx.Request.Path.Value ?? string.Empty;
        var allowed =
            p.StartsWith("/s/", StringComparison.OrdinalIgnoreCase) ||
            p.StartsWith("/api/public/shares/", StringComparison.OrdinalIgnoreCase) ||
            p.Equals("/share.css", StringComparison.OrdinalIgnoreCase) ||
            p.Equals("/share.js", StringComparison.OrdinalIgnoreCase) ||
            p.Equals("/favicon.png", StringComparison.OrdinalIgnoreCase);

        if (!allowed)
        {
            ctx.Response.StatusCode = 403;
            if (p.StartsWith("/api/", StringComparison.OrdinalIgnoreCase))
            {
                await ctx.Response.WriteAsJsonAsync(new
                {
                    error = "Public Internet chỉ mở trang chia sẻ /s/... Không cho phép truy cập trang Quản trị."
                });
            }
            else
            {
                ctx.Response.ContentType = "text/html; charset=utf-8";
                await ctx.Response.WriteAsync("""
                    <!DOCTYPE html><html lang="vi"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
                    <title>UpAnh Share</title>
                    <style>body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;background:#080b11;color:#f1f5f9;font-family:system-ui,sans-serif;padding:24px;text-align:center}.card{max-width:420px;background:#141a27;border:1px solid rgba(255,255,255,.12);border-radius:18px;padding:28px}</style>
                    </head><body><div class="card"><h2>UpAnh Public Share</h2><p>Tên miền Public này chỉ phục vụ xem liên kết chia sẻ dạng <code>/s/...</code>. Vui lòng mở đúng link chia sẻ mà chủ sở hữu đã gửi cho bạn.</p></div></body></html>
                    """);
            }
            return;
        }
    }

    await next();
});

app.UseDefaultFiles();
app.UseStaticFiles();

app.MapAuthEndpoints();
app.MapSyncEndpoints();
app.MapMediaEndpoints();
app.MapFolderEndpoints();
app.MapShareEndpoints();
app.MapAdminEndpoints();

app.Run();
