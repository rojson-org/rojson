using Rojson;

var builder = WebApplication.CreateBuilder(args);
builder.WebHost.ConfigureKestrel(o => o.Limits.MaxRequestBodySize = 10 << 20);
var app = builder.Build();

var camel = new RojsonOptions { CamelCase = true };
var limits = new RojsonOptions { MaxValues = 1_000_000, MaxBytes = 50_000_000 };
var orders = new List<Order>
{
    new(1, new("Kelly"), 59.90m),
    new(2, new("Lucas"), 12.50m),
};

app.MapGet("/orders", (HttpRequest req, HttpResponse res) =>
{
    res.Headers.Vary = "Accept";
    return req.Headers.Accept.ToString().Contains(RojsonSerializer.ContentType)
        ? Results.Bytes(RojsonSerializer.Serialize(orders, camel), RojsonSerializer.ContentType)
        : Results.Json(orders);
});

app.MapPost("/orders", async (HttpRequest req) =>
{
    using var body = new MemoryStream();
    await req.Body.CopyToAsync(body);
    try
    {
        var received = RojsonSerializer.Deserialize<List<Order>>(body.ToArray(), limits);
        return received is null
            ? Results.BadRequest(new { error = "expected a list of orders" })
            : Results.Bytes(RojsonSerializer.Serialize(new { received = received.Count }), RojsonSerializer.ContentType);
    }
    catch (RojsonException)
    {
        return Results.BadRequest(new { error = "invalid content" });
    }
});

app.Run("http://0.0.0.0:8000");

record Customer(string Name);
record Order(long Id, Customer Customer, decimal Total);
