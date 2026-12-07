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

app.UseDefaultFiles();
app.UseStaticFiles();

app.MapAuthEndpoints();
app.MapSyncEndpoints();
app.MapMediaEndpoints();
app.MapFolderEndpoints();
app.MapShareEndpoints();
app.MapAdminEndpoints();

app.Run();
