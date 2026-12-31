using System.Collections;
using System.Dynamic;
using System.Globalization;
using System.IO.Compression;
using System.Numerics;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using Rojson;

CultureInfo.CurrentCulture = new CultureInfo("de-DE");
var utf8 = new UTF8Encoding(false);
if (args.Length > 0)
{
    var output = new StringBuilder();
    using var input = new StreamReader(Console.OpenStandardInput(), utf8);
    foreach (string line in input.ReadToEnd().Split('\n'))
    {
        if (args[0] == "read")
        {
            try
            {
                WriteJson(RojsonSerializer.Deserialize(Convert.FromHexString(line)), output);
            }
            catch (RojsonException)
            {
                output.Append("ERROR");
            }
        }
        else
        {
            output.Append(Convert.ToHexString(RojsonSerializer.Serialize(ParseJson(line), new() { Compress = args[0] == "write" })).ToLowerInvariant());
        }
        output.Append('\n');
    }
    using var stdout = Console.OpenStandardOutput();
    stdout.Write(utf8.GetBytes(output.ToString()));
    return;
}

string folder = AppContext.BaseDirectory;
while (!File.Exists(Path.Combine(folder, "spec/conformance.json"))) folder = Path.GetDirectoryName(folder)!;
using var kit = JsonDocument.Parse(File.ReadAllText(Path.Combine(folder, "spec/conformance.json")));
var valid = kit.RootElement.GetProperty("valid").EnumerateArray().ToList();
var invalid = kit.RootElement.GetProperty("invalid").EnumerateArray().ToList();
foreach (var c in valid)
{
    string name = c.GetProperty("name").GetString()!;
    object? expected = ParseJson(c.GetProperty("json").GetString()!);
    Require(Same(RojsonSerializer.Deserialize(Hex(c)), expected), name);
    Require(Same(RojsonSerializer.Deserialize(RojsonSerializer.Serialize(expected)), expected), name + ", rewritten");
    Require(Same(RojsonSerializer.Deserialize(RojsonSerializer.Serialize(expected, new() { Compress = false })), expected), name + ", rewritten without compression");
}
foreach (var c in invalid) Rejects(() => RojsonSerializer.Deserialize(Hex(c)), c.GetProperty("name").GetString()!);

var rows = new List<object?>();
for (long i = 0; i < 5000; i++)
{
    var row = new Dictionary<string, object?> { ["id"] = i, ["t"] = $"text {i % 9}", ["v"] = i / 4.0, ["q"] = i % 7 == 0 ? null : i };
    if (i % 3 == 0) row["日本"] = new List<object?> { i, "x" };
    rows.Add(row);
}
byte[] encoded = RojsonSerializer.Serialize(rows);
Require(Same(RojsonSerializer.Deserialize(encoded), rows), "table");
Require(Same(((IList)RojsonSerializer.Deserialize(encoded, new() { Fields = ["v"] })!)[2], new Dictionary<string, object?> { ["v"] = 0.5 }), "one field");
Rejects(() => RojsonSerializer.Deserialize(encoded, new() { MaxValues = 100 }), "MaxValues");
Rejects(() => RojsonSerializer.Deserialize(encoded, new() { MaxBytes = 100 }), "MaxBytes");
byte[] Encode(params (string, object?)[] fields) => RojsonSerializer.Serialize(fields.ToDictionary(x => x.Item1, x => x.Item2));
Rejects(() => RojsonSerializer.Deserialize<Account>(Encode(("Admin", true), ("admin", false))), "two spellings of the same property");
Rejects(() => RojsonSerializer.Deserialize<FixedAccount>(Encode(("Admin", true), ("admin", false))), "two spellings of the same parameter");
Require(RojsonSerializer.Deserialize<Account>(Encode(("admin", true)))!.Admin && RojsonSerializer.Deserialize<FixedAccount>(Encode(("admin", true)))!.Admin, "another spelling");
Rejects(() => RojsonSerializer.Deserialize<Account>(Encode(("Total", new string('9', 5000)))), "integer with too many digits");
Rejects(() => RojsonSerializer.Deserialize<Account>(Encode(("Queue", new List<object?> { 1L }))), "type without a list constructor");
for (int i = 0; i < Math.Min(500, encoded.Length); i++) Rejects(() => RojsonSerializer.Deserialize(encoded[..i]), "truncated");

var order = new Order(7, Guid.NewGuid(), Status.Paid, new DateTimeOffset(2026, 12, 30, 11, 0, 0, 250, TimeSpan.FromHours(-3)), new DateOnly(2027, 1, 5),
    [new Item { Sku = "A-1", Quantity = 2, Price = 59.90m }], new() { ["service"] = 5 }, null, [255, 0, 1], [1.5, 2], true) { UpdatedAt = new DateTime(2026, 1, 2, 3, 4, 5, DateTimeKind.Utc) };
foreach (bool camel in new[] { true, false })
{
    byte[] document = RojsonSerializer.Serialize(new[] { order, order }, new() { CamelCase = camel });
    Order copy = RojsonSerializer.Deserialize<List<Order>>(document)![1];
    Require(copy.Id == 7 && copy.Key == order.Key && copy.Status == Status.Paid && copy.CreatedAt == order.CreatedAt && copy.DeliveryDate == order.DeliveryDate && copy.Items[0].Price == 59.90m && copy.Items[0].Quantity == 2
        && copy.Ratings["service"] == 5 && copy.Coupon is null && copy.Photo.SequenceEqual(order.Photo) && copy.Measurements.SequenceEqual(order.Measurements) && copy.Paid && copy.UpdatedAt == order.UpdatedAt, "record");
    var raw = (IDictionary)((IList)RojsonSerializer.Deserialize(document)!)[0]!;
    Require(raw.Contains(camel ? "key" : "Key") && !raw.Contains("Secret") && !raw.Contains("secret") && raw.Contains("note"), "property names");
}
Require(Same(RojsonSerializer.Deserialize(RojsonSerializer.Serialize(new { a = 1, b = new[] { 0.1f } })), ParseJson("""{"a":1,"b":[0.1]}""")), "anonymous type");
Require(Same(RojsonSerializer.Deserialize(RojsonSerializer.Serialize(JsonDocument.Parse("""{"a":[1,2.5,"x",null,true,99999999999999999999]}"""))),
    ParseJson("""{"a":[1,2.5,"x",null,true,99999999999999999999]}""")), "JsonDocument");
IDictionary<string, object?> expando = new ExpandoObject();
expando["a"] = 1;
Require(Same(RojsonSerializer.Deserialize(RojsonSerializer.Serialize(expando)), ParseJson("""{"a":1}""")), "ExpandoObject");
Require(RojsonSerializer.Deserialize<long[]>(RojsonSerializer.Serialize(new[] { long.MinValue, long.MaxValue, 0 }))!.SequenceEqual([long.MinValue, long.MaxValue, 0]), "extremes");
Require(RojsonSerializer.Deserialize<ulong>(RojsonSerializer.Serialize(ulong.MaxValue)) == ulong.MaxValue, "ulong");
Require(RojsonSerializer.Deserialize<Dictionary<int, string>>(RojsonSerializer.Serialize(new Dictionary<int, string> { [5] = "a" }))![5] == "a", "numeric key");
Require(RojsonSerializer.Deserialize<HashSet<int>>(RojsonSerializer.Serialize(new[] { 1, 2 }))!.Count == 2, "set");
Require((string?)RojsonSerializer.Deserialize(RojsonSerializer.Serialize(new DateTime(2026, 1, 2, 3, 4, 5))) == "2026-01-02T03:04:05", "DateTime without an offset");
Rejects(() => RojsonSerializer.Deserialize<Item>(RojsonSerializer.Serialize(new { Quantity = 1L << 40 })), "int out of range");
Rejects(() => RojsonSerializer.Deserialize<Item>(RojsonSerializer.Serialize(new { Quantity = "x" })), "text into int");
var cycle = new List<object?>();
cycle.Add(cycle);
foreach (object unsupported in new object[] { "\ud800", new Dictionary<string, int> { ["\ud800"] = 1 }, new object(), cycle, 0.12345678901234567890m, (Action)(() => { }),
    BigInteger.Pow(10, 5000), new int[2, 2] })
{
    Rejects(() => RojsonSerializer.Serialize(unsupported), $"{unsupported.GetType()}");
    Rejects(() => RojsonSerializer.Serialize(new[] { new { a = unsupported } }), $"{unsupported.GetType()} in a list");
}

byte[] photo = new byte[200_000];
new Random(1).NextBytes(photo);
byte[] photoDocument = RojsonSerializer.Serialize(new { photo });
Require(photoDocument.Length < 200_100 && Same(RojsonSerializer.Deserialize(photoDocument), new Dictionary<string, object?> { ["photo"] = photo }), "photo");

var stream = new MemoryStream();
RojsonSerializer.WriteStream(stream, rows.Take(2500));
RojsonSerializer.WriteStream(stream, rows.Skip(2500), append: true);
byte[] all = stream.ToArray();
Require(Same(RojsonSerializer.ReadStream<object>(new MemoryStream(all)).ToList(), rows), "stream");
Rejects(() => RojsonSerializer.Deserialize(all), "stream in place of a document");
Rejects(() => RojsonSerializer.ReadStream<object>(new MemoryStream(all[..^1])).Count(), "truncated stream");

var random = new Random(7);
int opened = 0, rejected = 0;
for (int i = 0; i < 12000; i++)
{
    var original = new byte[random.Next(i % 50 == 0 ? 70000 : 400)];
    int range = (i % 3) switch { 0 => 2, 1 => 20, _ => 256 };
    for (int k = 0; k < original.Length; k++) original[k] = (byte)random.Next(range);
    var buffer = new MemoryStream();
    using (var deflate = new DeflateStream(buffer, (CompressionLevel)(i % 4), true)) deflate.Write(original);
    byte[] deflated = buffer.ToArray();
    if (deflated.Length == 0) continue;
    Require(Inflater.Inflate(deflated, original.Length).AsSpan().SequenceEqual(original), $"inflate {i}");
    Rejects(() => Inflater.Inflate([.. deflated, 0], original.Length), "trailing byte");
    Rejects(() => Inflater.Inflate(deflated.AsSpan(0, deflated.Length - 1), original.Length), "truncated deflate");
    deflated[random.Next(Math.Min(deflated.Length, 60))] ^= (byte)(1 << random.Next(8));
    try
    {
        Inflater.Inflate(deflated, original.Length);
        opened++;
    }
    catch (RojsonException)
    {
        rejected++;
    }
}
Require(opened > 500 && rejected > 1000, $"inflate {opened} {rejected}");
Console.WriteLine($"OK: {valid.Count} valid cases, {invalid.Count} invalid");

static byte[] Hex(JsonElement c) => Convert.FromHexString(c.GetProperty("hex").GetString()!);

static void Require(bool ok, string name)
{
    if (!ok) throw new Exception($"failed: {name}");
}

static void Rejects(Action action, string name)
{
    try
    {
        action();
    }
    catch (RojsonException)
    {
        return;
    }
    throw new Exception($"should reject: {name}");
}

static object? ParseJson(string json)
{
    using var parsed = JsonDocument.Parse(json, new JsonDocumentOptions { MaxDepth = 2000 });
    return Unwrap(parsed.RootElement);

    static object? Unwrap(JsonElement element)
    {
        if (element.ValueKind == JsonValueKind.Array) return element.EnumerateArray().Select(Unwrap).ToList();
        if (element.ValueKind != JsonValueKind.Object) return TypeMapper.Simplify(element, false);
        var map = new Dictionary<string, object?>();
        foreach (var property in element.EnumerateObject()) map[property.Name] = Unwrap(property.Value);
        if (map.Count == 1 && map.TryGetValue("$bytes", out object? hex)) return Convert.FromHexString((string)hex!);
        return map.Count == 1 && map.TryGetValue("$float", out object? name) ? (string)name! switch { "NaN" => double.NaN, "inf" => double.PositiveInfinity, _ => double.NegativeInfinity } : map;
    }
}

static void WriteJson(object? x, StringBuilder output)
{
    switch (x)
    {
        case null:
            output.Append("null");
            break;
        case bool v:
            output.Append(v ? "true" : "false");
            break;
        case string s:
            output.Append(JsonSerializer.Serialize(s));
            break;
        case byte[] v:
            output.Append("{\"$bytes\":\"").Append(Convert.ToHexString(v).ToLowerInvariant()).Append("\"}");
            break;
        case double d when !double.IsFinite(d):
            output.Append("{\"$float\":\"").Append(double.IsNaN(d) ? "NaN" : d > 0 ? "inf" : "-inf").Append("\"}");
            break;
        case double d:
            string n = d.ToString("R", CultureInfo.InvariantCulture);
            output.Append(n).Append(n.AsSpan().IndexOfAny('.', 'E') < 0 ? ".0" : "");
            break;
        case IDictionary map:
            output.Append('{');
            foreach (DictionaryEntry e in map)
            {
                if (output[^1] != '{') output.Append(',');
                WriteJson(e.Key, output);
                WriteJson(e.Value, output.Append(':'));
            }
            output.Append('}');
            break;
        case IList list:
            output.Append('[');
            for (int i = 0; i < list.Count; i++) WriteJson(list[i], i > 0 ? output.Append(',') : output);
            output.Append(']');
            break;
        default:
            output.Append(((IFormattable)x).ToString(null, CultureInfo.InvariantCulture));
            break;
    }
}

static bool Same(object? a, object? b) => (a, b) switch
{
    (byte[] x, byte[] y) => x.AsSpan().SequenceEqual(y),
    (IDictionary x, IDictionary y) => x.Count == y.Count && x.Keys.Cast<object>().All(k => y.Contains(k) && Same(x[k], y[k])),
    (IList x, IList y) => x.Count == y.Count && Enumerable.Range(0, x.Count).All(i => Same(x[i], y[i])),
    (double x, double y) => double.IsNaN(x) ? double.IsNaN(y) : BitConverter.DoubleToInt64Bits(x) == BitConverter.DoubleToInt64Bits(y),
    _ => Equals(a, b),
};

internal enum Status { Open, Paid }

internal sealed class Item
{
    public string Sku { get; set; } = "";
    public int Quantity { get; set; }
    public decimal Price { get; set; }
    [JsonIgnore]
    public string Secret => "never written";
}

internal sealed record Order(long Id, Guid Key, Status Status, DateTimeOffset CreatedAt, DateOnly DeliveryDate, List<Item> Items, Dictionary<string, int> Ratings,
    [property: JsonPropertyName("note")] string? Coupon, byte[] Photo, double[] Measurements, bool Paid)
{
    public DateTime UpdatedAt { get; init; }
    [JsonIgnore]
    public string Secret => "never written";
}

internal sealed record FixedAccount(bool Admin);

internal sealed class Account
{
    public bool Admin { get; set; }
    public BigInteger Total { get; set; }
    public Lazy<int>? Queue { get; set; }
}
