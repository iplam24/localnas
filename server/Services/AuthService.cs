using System.Collections.Concurrent;
using System.Security.Cryptography;
using System.Text;
using Microsoft.Extensions.Options;
using UpAnh.Server.Data;
using UpAnh.Server.Options;

namespace UpAnh.Server.Services;

public sealed class AuthService
{
    public const string SessionCookieName = "upanh_session";
    private const string AdminPasswordHashKey = "admin_password_hash";
    private const string CookieSigningSecretKey = "cookie_signing_secret";

    private readonly UpAnhDb _db;
    private readonly StorageGuard _storage;
    private readonly UpAnhOptions _options;
    private readonly byte[] _offlineFallbackSecret = RandomNumberGenerator.GetBytes(32);

    private readonly ConcurrentDictionary<string, (long Id, DateTime CachedAtUtc)> _tokenCache = new();
    private readonly ConcurrentDictionary<long, DateTime> _lastUsedUpdatedAt = new();
    private readonly object _secretLock = new();
    private string? _cachedSecretVaultPath;
    private byte[]? _cachedSecretBytes;

    public AuthService(UpAnhDb db, StorageGuard storage, IOptions<UpAnhOptions> options)
    {
        _db = db;
        _storage = storage;
        _options = options.Value;
    }

    public void ClearCaches()
    {
        _tokenCache.Clear();
        _lastUsedUpdatedAt.Clear();
        lock (_secretLock)
        {
            _cachedSecretVaultPath = null;
            _cachedSecretBytes = null;
        }
    }

    public static string HashSecret(string raw) => HashPassword(raw);

    public static bool VerifySecret(string raw, string stored) => VerifyPasswordHash(raw, stored);

    public string SignShareToken(string payload)
    {
        var secretBytes = GetCookieSigningSecretBytes();
        return ComputeHmac(secretBytes, payload);
    }

    public bool VerifyShareToken(string payload, string sig)
    {
        if (string.IsNullOrEmpty(payload) || string.IsNullOrEmpty(sig))
            return false;

        var expectedDb = GetExistingCookieSigningSecretBytes();
        if (expectedDb is not null)
        {
            var expectedDbSig = ComputeHmac(expectedDb, payload);
            if (CryptographicOperations.FixedTimeEquals(
                Encoding.UTF8.GetBytes(sig),
                Encoding.UTF8.GetBytes(expectedDbSig)))
            {
                return true;
            }
        }

        var expectedOfflineSig = ComputeHmac(_offlineFallbackSecret, payload);
        return CryptographicOperations.FixedTimeEquals(
            Encoding.UTF8.GetBytes(sig),
            Encoding.UTF8.GetBytes(expectedOfflineSig));
    }

    private byte[]? GetExistingCookieSigningSecretBytes()
    {
        if (!_storage.IsOnline())
            return null;

        var currentVault = _storage.VaultPath;
        lock (_secretLock)
        {
            if (_cachedSecretBytes is not null &&
                string.Equals(_cachedSecretVaultPath, currentVault, StringComparison.OrdinalIgnoreCase))
            {
                return _cachedSecretBytes;
            }
        }

        using var conn = _db.OpenConnection();
        var secretHex = GetSetting(conn, CookieSigningSecretKey);
        if (string.IsNullOrEmpty(secretHex))
            return null;

        var bytes = Convert.FromHexString(secretHex);
        lock (_secretLock)
        {
            _cachedSecretVaultPath = currentVault;
            _cachedSecretBytes = bytes;
        }
        return bytes;
    }

    private byte[] GetCookieSigningSecretBytes()
    {
        if (_storage.IsOnline())
        {
            var currentVault = _storage.VaultPath;
            lock (_secretLock)
            {
                if (_cachedSecretBytes is not null &&
                    string.Equals(_cachedSecretVaultPath, currentVault, StringComparison.OrdinalIgnoreCase))
                {
                    return _cachedSecretBytes;
                }
            }

            using var conn = _db.OpenConnection();
            var secretHex = GetOrInitSetting(conn, CookieSigningSecretKey, GenerateRandomHexSecret);
            var bytes = Convert.FromHexString(secretHex);
            lock (_secretLock)
            {
                _cachedSecretVaultPath = currentVault;
                _cachedSecretBytes = bytes;
            }
            return bytes;
        }

        return _offlineFallbackSecret;
    }

    public bool VerifyAdminPassword(string password)
    {
        if (!_storage.IsOnline())
        {
            return CryptographicOperations.FixedTimeEquals(
                Encoding.UTF8.GetBytes(password ?? string.Empty),
                Encoding.UTF8.GetBytes(_options.InitialAdminPassword));
        }

        using var conn = _db.OpenConnection();
        var stored = GetOrInitSetting(conn, AdminPasswordHashKey, () => HashPassword(_options.InitialAdminPassword));
        return VerifyPasswordHash(password, stored);
    }

    public bool ChangeAdminPassword(string currentPassword, string newPassword)
    {
        if (string.IsNullOrWhiteSpace(newPassword) || newPassword.Length < 4)
            throw new ArgumentException("Mật khẩu mới phải có ít nhất 4 ký tự.");

        using var conn = _db.OpenConnection();
        var stored = GetOrInitSetting(conn, AdminPasswordHashKey, () => HashPassword(_options.InitialAdminPassword));
        if (!VerifyPasswordHash(currentPassword, stored))
            return false;

        var nextHash = HashPassword(newPassword);
        SetSetting(conn, AdminPasswordHashKey, nextHash);
        return true;
    }

    public string CreateSessionCookieValue()
    {
        byte[] secretBytes;
        if (_storage.IsOnline())
        {
            using var conn = _db.OpenConnection();
            var secretHex = GetOrInitSetting(conn, CookieSigningSecretKey, GenerateRandomHexSecret);
            secretBytes = Convert.FromHexString(secretHex);
        }
        else
        {
            secretBytes = _offlineFallbackSecret;
        }

        var expiry = DateTimeOffset.UtcNow.AddDays(30).ToUnixTimeSeconds();
        var payload = expiry.ToString();
        var sig = ComputeHmac(secretBytes, payload);
        return $"{payload}.{sig}";
    }

    public void SetSessionCookie(HttpContext ctx)
    {
        var value = CreateSessionCookieValue();
        ctx.Response.Cookies.Append(SessionCookieName, value, new CookieOptions
        {
            HttpOnly = true,
            SameSite = SameSiteMode.Lax,
            Path = "/",
            Expires = DateTimeOffset.UtcNow.AddDays(30),
            IsEssential = true
        });
    }

    public void ClearSessionCookie(HttpContext ctx)
    {
        ctx.Response.Cookies.Delete(SessionCookieName, new CookieOptions { Path = "/" });
    }

    public bool IsAdmin(HttpContext ctx)
    {
        if (!ctx.Request.Cookies.TryGetValue(SessionCookieName, out var cookieVal) || string.IsNullOrEmpty(cookieVal))
            return false;

        var parts = cookieVal.Split('.', 2);
        if (parts.Length != 2 || !long.TryParse(parts[0], out var expiryUnix))
            return false;

        if (DateTimeOffset.UtcNow.ToUnixTimeSeconds() > expiryUnix)
            return false;

        var dbSecret = GetExistingCookieSigningSecretBytes();
        if (dbSecret is not null)
        {
            var expectedDbSig = ComputeHmac(dbSecret, parts[0]);
            if (CryptographicOperations.FixedTimeEquals(
                Encoding.UTF8.GetBytes(parts[1]),
                Encoding.UTF8.GetBytes(expectedDbSig)))
            {
                return true;
            }
        }

        var expectedOfflineSig = ComputeHmac(_offlineFallbackSecret, parts[0]);
        return CryptographicOperations.FixedTimeEquals(
            Encoding.UTF8.GetBytes(parts[1]),
            Encoding.UTF8.GetBytes(expectedOfflineSig));
    }

    public bool IsAuthorized(HttpContext ctx)
    {
        if (IsAdmin(ctx))
            return true;

        if (!_storage.IsOnline())
            return false;

        var rawToken = ExtractDeviceToken(ctx);
        if (string.IsNullOrEmpty(rawToken))
            return false;

        var tokenHash = ComputeSha256Hex(rawToken);
        var nowUtc = DateTime.UtcNow;

        long id;
        if (_tokenCache.TryGetValue(tokenHash, out var cached) &&
            (nowUtc - cached.CachedAtUtc) < TimeSpan.FromSeconds(60))
        {
            id = cached.Id;
        }
        else
        {
            using var conn = _db.OpenConnection();
            using var cmd = conn.CreateCommand();
            cmd.CommandText = "SELECT id FROM device_tokens WHERE token_hash = $hash LIMIT 1;";
            cmd.Parameters.AddWithValue("$hash", tokenHash);
            var result = cmd.ExecuteScalar();
            if (result is null || result == DBNull.Value)
                return false;

            id = Convert.ToInt64(result);
            _tokenCache[tokenHash] = (id, nowUtc);
        }

        // Throttle last_used_at updates to at most once every 5 minutes per device token
        if (!_lastUsedUpdatedAt.TryGetValue(id, out var lastUpd) ||
            (nowUtc - lastUpd) >= TimeSpan.FromMinutes(5))
        {
            _lastUsedUpdatedAt[id] = nowUtc;
            try
            {
                using var conn = _db.OpenConnection();
                using var upd = conn.CreateCommand();
                upd.CommandText = "UPDATE device_tokens SET last_used_at = $now WHERE id = $id;";
                upd.Parameters.AddWithValue("$now", nowUtc.ToString("O"));
                upd.Parameters.AddWithValue("$id", id);
                upd.ExecuteNonQuery();
            }
            catch
            {
                // Best effort timestamp update; never fail an authorized request on lock contention
            }
        }

        return true;
    }

    public (DeviceTokenInfo Info, string RawToken) CreateDeviceToken(string name)
    {
        var cleanName = string.IsNullOrWhiteSpace(name) ? "Android Device" : name.Trim();
        var rawBytes = RandomNumberGenerator.GetBytes(32);
        var rawToken = Base64UrlEncode(rawBytes);
        var tokenHash = ComputeSha256Hex(rawToken);
        var prefix = rawToken[..8];
        var now = DateTime.UtcNow.ToString("O");

        using var conn = _db.OpenConnection();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            INSERT INTO device_tokens (name, token_hash, token_prefix, created_at)
            VALUES ($name, $hash, $prefix, $now);
            SELECT last_insert_rowid();
            """;
        cmd.Parameters.AddWithValue("$name", cleanName);
        cmd.Parameters.AddWithValue("$hash", tokenHash);
        cmd.Parameters.AddWithValue("$prefix", prefix);
        cmd.Parameters.AddWithValue("$now", now);
        var id = Convert.ToInt64(cmd.ExecuteScalar());

        return (new DeviceTokenInfo(id, cleanName, prefix, now, null), rawToken);
    }

    public List<DeviceTokenInfo> ListDeviceTokens()
    {
        using var conn = _db.OpenConnection();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT id, name, token_prefix, created_at, last_used_at FROM device_tokens ORDER BY id DESC;";
        using var reader = cmd.ExecuteReader();
        var list = new List<DeviceTokenInfo>();
        while (reader.Read())
        {
            list.Add(new DeviceTokenInfo(
                reader.GetInt64(0),
                reader.GetString(1),
                reader.GetString(2),
                reader.GetString(3),
                reader.IsDBNull(4) ? null : reader.GetString(4)));
        }
        return list;
    }

    public bool DeleteDeviceToken(long id)
    {
        using var conn = _db.OpenConnection();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "DELETE FROM device_tokens WHERE id = $id;";
        cmd.Parameters.AddWithValue("$id", id);
        var ok = cmd.ExecuteNonQuery() > 0;
        if (ok) ClearCaches();
        return ok;
    }

    private static string? ExtractDeviceToken(HttpContext ctx)
    {
        if (ctx.Request.Headers.TryGetValue("X-Api-Key", out var apiKey) && !string.IsNullOrWhiteSpace(apiKey))
            return apiKey.ToString().Trim();

        if (ctx.Request.Headers.TryGetValue("Authorization", out var auth))
        {
            var val = auth.ToString().Trim();
            if (val.StartsWith("Bearer ", StringComparison.OrdinalIgnoreCase))
                return val["Bearer ".Length..].Trim();
        }

        return null;
    }

    private static string GetOrInitSetting(Microsoft.Data.Sqlite.SqliteConnection conn, string key, Func<string> defaultFactory)
    {
        var existing = GetSetting(conn, key);
        if (existing is not null)
            return existing;

        var created = defaultFactory();
        SetSetting(conn, key, created);
        return created;
    }

    private static string? GetSetting(Microsoft.Data.Sqlite.SqliteConnection conn, string key)
    {
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT value FROM settings WHERE key = $key LIMIT 1;";
        cmd.Parameters.AddWithValue("$key", key);
        var val = cmd.ExecuteScalar();
        return val is null || val == DBNull.Value ? null : val.ToString();
    }

    private static void SetSetting(Microsoft.Data.Sqlite.SqliteConnection conn, string key, string value)
    {
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            INSERT INTO settings (key, value) VALUES ($key, $val)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value;
            """;
        cmd.Parameters.AddWithValue("$key", key);
        cmd.Parameters.AddWithValue("$val", value);
        cmd.ExecuteNonQuery();
    }

    private static string HashPassword(string password)
    {
        var salt = RandomNumberGenerator.GetBytes(16);
        var hash = Rfc2898DeriveBytes.Pbkdf2(password, salt, 100_000, HashAlgorithmName.SHA256, 32);
        return $"{Convert.ToBase64String(salt)}:{Convert.ToBase64String(hash)}";
    }

    private static bool VerifyPasswordHash(string password, string stored)
    {
        var parts = stored.Split(':', 2);
        if (parts.Length != 2)
            return false;

        var salt = Convert.FromBase64String(parts[0]);
        var expected = Convert.FromBase64String(parts[1]);
        var actual = Rfc2898DeriveBytes.Pbkdf2(password, salt, 100_000, HashAlgorithmName.SHA256, 32);
        return CryptographicOperations.FixedTimeEquals(actual, expected);
    }

    private static string GenerateRandomHexSecret()
    {
        return Convert.ToHexString(RandomNumberGenerator.GetBytes(32));
    }

    private static string ComputeHmac(byte[] key, string message)
    {
        using var hmac = new HMACSHA256(key);
        var hash = hmac.ComputeHash(Encoding.UTF8.GetBytes(message));
        return Base64UrlEncode(hash);
    }

    private static string ComputeSha256Hex(string input)
    {
        var hash = SHA256.HashData(Encoding.UTF8.GetBytes(input));
        return Convert.ToHexString(hash).ToLowerInvariant();
    }

    private static string Base64UrlEncode(byte[] bytes)
    {
        return Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');
    }
}
