# Globomantics.Orders.Contracts

This package contains the order summary contract used by the fictional
`orders-api` sample.

`OrderRules.Get(id)` returns an `OrderSummary` for a positive order ID. It
throws `ArgumentOutOfRangeException` when the ID is zero or negative.

| Order ID | Result |
| --- | --- |
| `42` | Returns an order summary with status `ready` |
| `0` | Throws `ArgumentOutOfRangeException` |
| `-1` | Throws `ArgumentOutOfRangeException` |

Callers should validate that the ID is positive before requesting an order.
Invalid IDs should be rejected rather than replaced with a default order ID.
The existing `Orders.Checks` console program checks a positive ID, zero and
minus one.

```csharp
using Globomantics.Orders.Contracts;

var order = OrderRules.Get(42);
Console.WriteLine(order.Status); // ready
```
