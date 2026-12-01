using System.Text.Json;
using System.Text.RegularExpressions;

namespace Globomantics.Orders.Api;

public sealed record CheckResult(string Name, bool Ok);

public sealed record ValidationResult(bool Valid, string? OrderId, decimal? Total, IReadOnlyList<CheckResult> Checks);

/// <summary>Release-specific extra checks, layered on the shared contract.</summary>
public interface IReleaseRules
{
    string Name { get; }
    IEnumerable<CheckResult> ExtraChecks(JsonElement order);
}

public sealed class BaselineRules : IReleaseRules
{
    public string Name => "baseline";
    public IEnumerable<CheckResult> ExtraChecks(JsonElement order) => Array.Empty<CheckResult>();
}

/// <summary>
/// Candidate release. Default build: adds a "currency is supported" check that
/// accepts every 3-letter uppercase code the shared contract accepts, so USD and
/// EUR orders both pass.
/// Build with -p:SeededDefect=true (SEEDED_DEFECT) to reproduce the teaching
/// defect: only USD is accepted, so a valid EUR order is wrongly rejected while
/// a USD smoke fixture still passes. That build is for a separate failure and
/// recovery scenario and must never be mixed with the healthy candidate.
/// </summary>
public sealed class CandidateRules : IReleaseRules
{
    public string Name => "candidate";
    public IEnumerable<CheckResult> ExtraChecks(JsonElement order)
    {
        var ok = order.ValueKind == JsonValueKind.Object
            && order.TryGetProperty("currency", out var c)
            && c.ValueKind == JsonValueKind.String
#if SEEDED_DEFECT
            && c.GetString() == "USD";
#else
            && c.GetString() is { Length: 3 } code && code.All(ch => ch is >= 'A' and <= 'Z');
#endif
        yield return new CheckResult("currency is supported", ok);
    }
}

public static class ReleaseRules
{
    // Chosen at compile time (-p:ReleaseVariant=candidate), so the two
    // releases are different binaries.
#if CANDIDATE_RULES
    public static readonly IReleaseRules Active = new CandidateRules();
#else
    public static readonly IReleaseRules Active = new BaselineRules();
#endif
    public static string CompiledVariant => Active.Name;
}

public static partial class OrderValidator
{
    [GeneratedRegex("^[A-Z]{3}$")]
    private static partial Regex Currency();

    public static ValidationResult Validate(JsonElement order, IReleaseRules rules)
    {
        var obj = order.ValueKind == JsonValueKind.Object;
        string? Str(string name) =>
            obj && order.TryGetProperty(name, out var p) && p.ValueKind == JsonValueKind.String ? p.GetString() : null;

        var orderId = Str("orderId");
        var lines = obj && order.TryGetProperty("lines", out var l) && l.ValueKind == JsonValueKind.Array
            ? l.EnumerateArray().ToList() : new List<JsonElement>();

        var checks = new List<CheckResult>
        {
            new("orderId present", !string.IsNullOrEmpty(orderId)),
            new("customerId present", !string.IsNullOrEmpty(Str("customerId"))),
            new("currency is a 3-letter code", Currency().IsMatch(Str("currency") ?? "")),
            new("at least one line", lines.Count > 0),
            new("every line has sku, integer quantity > 0 and unitPrice >= 0",
                lines.Count > 0 && lines.All(x => ParseLine(x, out _, out _))),
        };
        checks.AddRange(rules.ExtraChecks(order));
        var valid = checks.All(c => c.Ok);
        decimal? total = null;
        if (valid)
        {
            total = 0m;
            foreach (var line in lines)
            {
                ParseLine(line, out var q, out var price);
                total += q * price;
            }
            total = Math.Round(total.Value, 2, MidpointRounding.AwayFromZero);
        }
        return new ValidationResult(valid, orderId, total, checks);
    }

    private static bool ParseLine(JsonElement line, out decimal quantity, out decimal unitPrice)
    {
        quantity = 0; unitPrice = 0;
        if (line.ValueKind != JsonValueKind.Object) return false;
        if (!line.TryGetProperty("sku", out var sku) || sku.ValueKind != JsonValueKind.String || sku.GetString() is not { Length: > 0 }) return false;
        if (!line.TryGetProperty("quantity", out var q) || q.ValueKind != JsonValueKind.Number || !q.TryGetDecimal(out quantity)
            || quantity <= 0 || quantity != decimal.Truncate(quantity)) return false;
        return line.TryGetProperty("unitPrice", out var p) && p.ValueKind == JsonValueKind.Number
            && p.TryGetDecimal(out unitPrice) && unitPrice >= 0;
    }
}
