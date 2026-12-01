using System.Diagnostics;
using Microsoft.OpenTelemetry;
using OpenTelemetry;
using OpenTelemetry.Resources;

namespace Globomantics.Orders.Api;

/// <summary>
/// Request telemetry for Application Insights through the Microsoft OpenTelemetry
/// Distro for .NET (package Microsoft.OpenTelemetry). Telemetry is OFF unless
/// APPLICATIONINSIGHTS_CONNECTION_STRING is set, so local runs and tests contact nothing.
/// </summary>
public static class OrdersTelemetry
{
    public const string RoleName = "gmb-orders-api";

    // Rehearsal only: produces the "no release identity" condition. Never set on a release under test.
    private static bool OmitIdentity =>
        Environment.GetEnvironmentVariable("TELEMETRY_OMIT_RELEASE_IDENTITY") == "1";

    public static bool Enabled =>
        !string.IsNullOrWhiteSpace(Environment.GetEnvironmentVariable("APPLICATIONINSIGHTS_CONNECTION_STRING"));

    public static void AddOrdersTelemetry(this WebApplicationBuilder builder)
    {
        if (!Enabled) return;
        // Documented opt-in: keep URL query strings (which can carry SAS/signature
        // values) redacted in the emitted request URL.
        if (Environment.GetEnvironmentVariable("OTEL_DOTNET_EXPERIMENTAL_ASPNETCORE_DISABLE_URL_QUERY_REDACTION") is null)
            Environment.SetEnvironmentVariable("OTEL_DOTNET_EXPERIMENTAL_ASPNETCORE_DISABLE_URL_QUERY_REDACTION", "false");

        // ASP.NET Core's "Request starting ..." Information log embeds the raw query
        // string, and the distro exports ILogger records as traces. Silence only that
        // category below Warning so inbound query credentials never reach telemetry.
        builder.Logging.AddFilter("Microsoft.AspNetCore.Hosting.Diagnostics", LogLevel.Warning);

        // The release identity comes from the artifact's marker file, never from an app setting.
        var markerFile = Path.Combine(builder.Environment.ContentRootPath, "release-marker.txt");
        var marker = File.Exists(markerFile) ? File.ReadAllText(markerFile).Trim() : null;

        builder.Services.AddOpenTelemetry()
            .UseMicrosoftOpenTelemetry(options =>
            {
                options.Exporters = ExportTarget.AzureMonitor;
                // Keep every request: fixed-percentage sampling at 100 percent
                // (TracesPerSecond must be null or the 5/s rate-limited default applies).
                options.AzureMonitor.TracesPerSecond = null;
                options.AzureMonitor.SamplingRatio = 1.0F;
                options.AzureMonitor.EnableLiveMetrics = false;
            })
            // service.name -> cloud role name; service.version -> application version.
            .ConfigureResource(r => r.AddService(RoleName, serviceVersion: marker));
    }

    /// <summary>
    /// Adds the release identity to the server request activity and marks every
    /// HTTP status >= 400 as unsuccessful (ASP.NET Core instrumentation only marks 5xx).
    /// No request body or header content is read here.
    /// </summary>
    public static void UseOrdersTelemetryTags(this WebApplication app)
    {
        var markerFile = Path.Combine(app.Environment.ContentRootPath, "release-marker.txt");
        app.Use(async (context, next) =>
        {
            var activity = Activity.Current;
            if (activity is not null && !OmitIdentity && File.Exists(markerFile))
                activity.SetTag("releaseId", File.ReadAllText(markerFile).Trim());
            await next(context);
            if (activity is not null && context.Response.StatusCode >= 400)
                activity.SetStatus(ActivityStatusCode.Error);
        });
    }

    /// <summary>Order variant label: only a 3-letter uppercase code is copied, else "other".</summary>
    public static string CurrencyLabel(System.Text.Json.JsonElement order)
    {
        if (order.ValueKind == System.Text.Json.JsonValueKind.Object
            && order.TryGetProperty("currency", out var c) && c.ValueKind == System.Text.Json.JsonValueKind.String
            && c.GetString() is { Length: 3 } s && s.All(ch => ch is >= 'A' and <= 'Z'))
            return s;
        return "other";
    }
}
