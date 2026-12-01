using Globomantics.Orders.Api;

var builder = WebApplication.CreateBuilder(args);
// Local runs: honour PORT / WEBSITES_PORT like the course's earlier sample did,
// unless ASPNETCORE_URLS is already set (App Service sets its own binding).
var port = Environment.GetEnvironmentVariable("PORT") ?? Environment.GetEnvironmentVariable("WEBSITES_PORT");
if (!string.IsNullOrEmpty(port) && string.IsNullOrEmpty(Environment.GetEnvironmentVariable("ASPNETCORE_URLS")))
{
    builder.WebHost.UseUrls($"http://0.0.0.0:{port}");
}
builder.AddOrdersTelemetry(); // no-op without APPLICATIONINSIGHTS_CONNECTION_STRING
var app = builder.Build();
app.MapOrdersApi();
app.Run();
