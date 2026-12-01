using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Globomantics.Orders.Contracts;

namespace Globomantics.Orders.Api;

public static class OrdersEndpoints
{
    private const int MaxBodyBytes = 16 * 1024;

    // Files whose SHA-256 /release/build reports: the marker from the content
    // root, the rest from the application directory. node_modules has no
    // equivalent; the framework runtime and platform are NOT covered.
    public static readonly string[] BuildFiles =
    {
        "release-marker.txt", "Orders.Api.dll", "Orders.Contracts.dll",
        "Orders.Api.deps.json", "Orders.Api.runtimeconfig.json",
    };

    public static void MapOrdersApi(this WebApplication app)
    {
        var contentRoot = app.Environment.ContentRootPath;
        var jsonOptions = new JsonSerializerOptions(JsonSerializerDefaults.Web);

        app.UseOrdersTelemetryTags();

        app.MapGet("/health", () => Results.Ok(new { status = "ok" }));
        app.MapGet("/orders/{id:int}", IResult (int id) =>
            id <= 0 ? Results.BadRequest() : Results.Ok(OrderRules.Get(id)));

        // Release identity comes from the artifact (a file inside the ZIP), never
        // from an app setting. Without a marker, /release keeps its earlier
        // behaviour: the CI evidence text if present, else 404.
        app.MapGet("/release", IResult () =>
        {
            var marker = ReadMarker(contentRoot);
            if (marker is not null) return Results.Text(marker, "text/plain");
            var evidence = Path.Combine(contentRoot, "release-evidence.txt");
            return File.Exists(evidence)
                ? Results.Text(File.ReadAllText(evidence), "text/plain")
                : Results.NotFound();
        });

        app.MapGet("/release/build", IResult () =>
        {
            var marker = ReadMarker(contentRoot);
            if (marker is null) return Results.NotFound();
            var files = new SortedDictionary<string, string?>(StringComparer.Ordinal);
            foreach (var name in BuildFiles)
            {
                var path = Path.Combine(name == "release-marker.txt" ? contentRoot : AppContext.BaseDirectory, name);
                files[name] = File.Exists(path) ? Convert.ToHexStringLower(SHA256.HashData(File.ReadAllBytes(path))) : null;
            }
            // Self-report of the app about selected files; not remote attestation.
            return Results.Json(new { release = marker, rules = ReleaseRules.CompiledVariant, files }, jsonOptions);
        });

        app.MapGet("/health/ready", () => Results.Text("ready", "text/plain"));

        // Non-destructive: validates and answers; writes nothing.
        app.MapPost("/orders/validate", async (HttpRequest request) =>
        {
            var marker = ReadMarker(contentRoot) ?? "unknown";
            using var buffer = new MemoryStream();
            var chunk = new byte[4096];
            int read;
            while ((read = await request.Body.ReadAsync(chunk)) > 0)
            {
                buffer.Write(chunk, 0, read);
                if (buffer.Length > MaxBodyBytes)
                    return Results.Json(new { valid = false, release = marker, error = "body too large" }, jsonOptions, statusCode: 413);
            }
            JsonDocument doc;
            try { doc = JsonDocument.Parse(buffer.ToArray()); }
            catch (JsonException)
            {
                return Results.Json(new { valid = false, release = marker, error = "invalid JSON" }, jsonOptions, statusCode: 400);
            }
            using (doc)
            {
                Activity.Current?.SetTag("orderCurrency", OrdersTelemetry.CurrencyLabel(doc.RootElement));
                var r = OrderValidator.Validate(doc.RootElement, ReleaseRules.Active);
                var body = new { r.Valid, r.OrderId, r.Total, Checks = r.Checks.Select(c => new { c.Name, c.Ok }), Release = marker };
                return Results.Json(body, jsonOptions, statusCode: r.Valid ? 200 : 422);
            }
        });
    }

    private static string? ReadMarker(string contentRoot)
    {
        var path = Path.Combine(contentRoot, "release-marker.txt");
        return File.Exists(path) ? File.ReadAllText(path).Trim() : null;
    }
}
