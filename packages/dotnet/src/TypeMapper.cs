using System.Collections;
using System.Collections.Concurrent;
using System.Globalization;
using System.Numerics;
using System.Reflection;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;

namespace Rojson;

internal static class TypeMapper
{
    private static readonly CultureInfo Invariant = CultureInfo.InvariantCulture;

    public static object? Simplify(object? x, bool camelCase)
    {
        switch (x)
        {
            case null or string or long or double or bool or byte[]:
                return x;
            case int or short or sbyte or byte or ushort or uint:
                return Convert.ToInt64(x, Invariant);
            case ulong u:
                return u <= long.MaxValue ? (object)(long)u : (BigInteger)u;
            case BigInteger b:
                return b >= long.MinValue && b <= long.MaxValue ? (object)(long)b : b;
            case float f:
                return float.IsFinite(f) ? double.Parse(f.ToString("R", Invariant), Invariant) : (double)f;
            case decimal d:
                double y = (double)d;
                if (!decimal.TryParse(y.ToString("R", Invariant), NumberStyles.Float, Invariant, out decimal roundTripped) || roundTripped != d)
                {
                    throw new RojsonException($"decimal has more digits than a double can hold: write it as text, {d.ToString(Invariant)}");
                }
                return y;
            case char or Enum or Uri:
                return x.ToString();
            case Guid g:
                return g.ToString("D");
            case DateTime d:
                return FormatDateTime(d) + d.Kind switch
                {
                    DateTimeKind.Utc => "Z",
                    DateTimeKind.Local => FormatOffset(TimeZoneInfo.Local.GetUtcOffset(d)),
                    _ => "",
                };
            case DateTimeOffset d:
                return FormatDateTime(d.DateTime) + FormatOffset(d.Offset);
            case DateOnly d:
                return d.ToString("yyyy-MM-dd", Invariant);
            case TimeOnly t:
                return t.ToString("HH:mm:ss.FFFFFFF", Invariant);
            case TimeSpan t:
                return t.ToString("c", Invariant);
            case ReadOnlyMemory<byte> m:
                return m.ToArray();
            case Memory<byte> m:
                return m.ToArray();
            case ArraySegment<byte> m:
                return m.ToArray();
            case JsonElement j:
                return FromJson(j);
            case JsonDocument j:
                return FromJson(j.RootElement);
            case JsonNode j:
                return FromJson(JsonSerializer.SerializeToElement(j));
            case Array a when a.Rank > 1:
                throw new RojsonException("arrays with more than one dimension are not supported: use an array of arrays");
            case IDictionary or IList:
                return x;
            case IEnumerable<KeyValuePair<string, object?>> pairs:
                return new Dictionary<string, object?>(pairs);
            case IEnumerable e:
                return e.Cast<object?>().ToList();
            case Delegate or Type or Stream or Half or Int128 or UInt128:
                throw new RojsonException($"unsupported type: {x.GetType()}");
        }
        return ClassInfo.For(x.GetType()).ToDictionary(x, camelCase);
    }

    private static string FormatDateTime(DateTime d)
    {
        long fraction = d.Ticks % TimeSpan.TicksPerSecond;
        return d.ToString(fraction == 0 ? "yyyy-MM-dd'T'HH:mm:ss" : fraction % 10_000 == 0 ? "yyyy-MM-dd'T'HH:mm:ss.fff"
            : fraction % 10 == 0 ? "yyyy-MM-dd'T'HH:mm:ss.ffffff" : "yyyy-MM-dd'T'HH:mm:ss.fffffff", Invariant);
    }

    private static string FormatOffset(TimeSpan t) => t == TimeSpan.Zero ? "Z" : (t < TimeSpan.Zero ? "-" : "+") + t.ToString(@"hh\:mm", Invariant);

    private static object? FromJson(JsonElement j)
    {
        switch (j.ValueKind)
        {
            case JsonValueKind.Object:
                var d = new Dictionary<string, object?>();
                foreach (var p in j.EnumerateObject()) d[p.Name] = p.Value;
                return d;
            case JsonValueKind.Array:
                return j.EnumerateArray().Select(y => (object?)y).ToList();
            case JsonValueKind.Number:
                string s = j.GetRawText();
                return s.AsSpan().IndexOfAny('.', 'e', 'E') >= 0 ? j.GetDouble() : j.TryGetInt64(out long n) ? (object)n : ParseInteger(s);
            case JsonValueKind.String:
                return j.GetString();
            case JsonValueKind.True or JsonValueKind.False:
                return j.GetBoolean();
            default:
                return null;
        }
    }

    private static BigInteger ParseInteger(string s) => s.Length <= 4301 ? BigInteger.Parse(s, Invariant) : throw new RojsonException("integer with more than 4300 digits");

    public static object? ConvertTo(object? x, Type t)
    {
        if (t == typeof(object)) return x;
        Type? nullable = Nullable.GetUnderlyingType(t);
        if (x is null)
        {
            return !t.IsValueType || nullable is not null ? null : throw new RojsonException($"null does not fit in {t.Name}");
        }
        t = nullable ?? t;
        if (t.IsInstanceOfType(x) && x is not (IList and not byte[]) and not IDictionary) return x;
        try
        {
            if (ConvertValue(x, t) is object r) return r;
        }
        catch (Exception e) when (e is FormatException or OverflowException or ArgumentException or MissingMethodException)
        {
            throw new RojsonException($"{Describe(x)} does not fit in {t.Name}", e);
        }
        throw new RojsonException($"{Describe(x)} does not fit in {t.Name}");
    }

    private static string Describe(object x)
    {
        string s = x switch
        {
            byte[] => "byte[]",
            IDictionary => "object",
            IList => "list",
            _ => Convert.ToString(x, Invariant)!,
        };
        return s.Length > 60 ? s[..60] + "..." : s;
    }

    private static object? ConvertValue(object x, Type t)
    {
        switch (x)
        {
            case long n:
                if (t.IsEnum) return Enum.ToObject(t, n);
                if (t == typeof(double) || t == typeof(float))
                {
                    double y = t == typeof(float) ? (float)n : n;
                    if (new BigInteger(y) != n) throw new OverflowException();
                    return t == typeof(float) ? (float)y : y;
                }
                if (t == typeof(BigInteger)) return new BigInteger(n);
                return t.IsPrimitive && t != typeof(bool) && t != typeof(char) || t == typeof(decimal) ? Convert.ChangeType(n, t, Invariant) : null;
            case double n:
                return t == typeof(float) ? (float)n : t == typeof(decimal) ? decimal.Parse(n.ToString("R", Invariant), NumberStyles.Float, Invariant) : null;
            case BigInteger n:
                return t == typeof(ulong) ? checked((ulong)n) : t == typeof(decimal) ? checked((decimal)n) : null;
            case byte[] b:
                return t == typeof(ReadOnlyMemory<byte>) ? new ReadOnlyMemory<byte>(b) : t == typeof(Memory<byte>) ? new Memory<byte>(b) : null;
            case string s:
                return FromText(s, t);
            case IDictionary d:
                return FromObject((Dictionary<string, object?>)d, t);
            case IList l:
                return FromList(l, t);
        }
        return null;
    }

    private static object? FromText(string s, Type t)
    {
        const DateTimeStyles roundtrip = DateTimeStyles.RoundtripKind;
        return t.IsEnum ? Enum.Parse(t, s) : t == typeof(Guid) ? Guid.Parse(s) : t == typeof(DateTime) ? DateTime.Parse(s, Invariant, roundtrip)
            : t == typeof(DateTimeOffset) ? DateTimeOffset.Parse(s, Invariant, DateTimeStyles.AssumeUniversal) : t == typeof(DateOnly) ? DateOnly.ParseExact(s, "yyyy-MM-dd", Invariant)
            : t == typeof(TimeOnly) ? TimeOnly.Parse(s, Invariant) : t == typeof(TimeSpan) ? TimeSpan.ParseExact(s, "c", Invariant)
            : t == typeof(char) && s.Length == 1 ? s[0] : t == typeof(Uri) ? new Uri(s, UriKind.RelativeOrAbsolute)
            : t == typeof(decimal) ? decimal.Parse(s, NumberStyles.Float, Invariant) : t == typeof(BigInteger) ? ParseInteger(s) : null;
    }

    private static object? FromList(IList l, Type t)
    {
        if (t.IsArray)
        {
            Type e = t.GetElementType()!;
            var a = Array.CreateInstance(e, l.Count);
            for (int i = 0; i < l.Count; i++) a.SetValue(ConvertTo(l[i], e), i);
            return a;
        }
        if (t == typeof(IList) || t == typeof(IEnumerable) || t == typeof(ICollection)) return l;
        if (!t.IsGenericType || t.GetGenericArguments() is not [Type item]) return null;
        Type listType = typeof(List<>).MakeGenericType(item);
        var output = (IList)Activator.CreateInstance(listType, l.Count)!;
        foreach (object? y in l) output.Add(ConvertTo(y, item));
        if (t.IsAssignableFrom(listType)) return output;
        Type setType = typeof(HashSet<>).MakeGenericType(item);
        return Activator.CreateInstance(t.IsAssignableFrom(setType) ? setType : t, output);
    }

    private static object? FromObject(Dictionary<string, object?> d, Type t)
    {
        if (t.IsAssignableFrom(typeof(Dictionary<string, object?>))) return d;
        if (t.IsGenericType && t.GetGenericArguments() is [Type k, Type v])
        {
            Type dictionaryType = typeof(Dictionary<,>).MakeGenericType(k, v);
            if (t.IsAssignableFrom(dictionaryType))
            {
                var output = (IDictionary)Activator.CreateInstance(dictionaryType)!;
                foreach (var (name, x) in d)
                {
                    object key = k.IsPrimitive && k != typeof(char) ? Convert.ChangeType(name, k, Invariant) : ConvertTo(name, k)!;
                    output.Add(key, ConvertTo(x, v));
                }
                return output;
            }
        }
        return t.IsPrimitive || t.IsInterface || t.IsAbstract || t.IsArray || t.Namespace?.StartsWith("System") == true ? null : ClassInfo.For(t).FromDictionary(d);
    }

    private sealed class ClassInfo
    {
        private static readonly ConcurrentDictionary<Type, ClassInfo> Cache = new();
        private readonly Type _type;
        private readonly List<(string Name, string Camel, PropertyInfo Property)> _readable = [];
        private readonly Dictionary<string, PropertyInfo> _writable = new(StringComparer.OrdinalIgnoreCase);
        private readonly ConstructorInfo? _constructor;
        private readonly (string Name, ParameterInfo Parameter)[] _parameters = [];

        public static ClassInfo For(Type t) => Cache.GetOrAdd(t, static k => new ClassInfo(k));

        private ClassInfo(Type t)
        {
            _type = t;
            var names = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (var p in t.GetProperties(BindingFlags.Public | BindingFlags.Instance))
            {
                if (p.GetIndexParameters().Length > 0 || p.GetCustomAttribute<JsonIgnoreAttribute>() is { Condition: JsonIgnoreCondition.Always }) continue;
                string? customName = p.GetCustomAttribute<JsonPropertyNameAttribute>()?.Name;
                string name = customName ?? p.Name;
                names[p.Name] = name;
                if (p.GetMethod?.IsPublic == true) _readable.Add((name, customName ?? JsonNamingPolicy.CamelCase.ConvertName(name), p));
                if (p.SetMethod?.IsPublic == true) _writable[name] = p;
            }
            var constructors = t.GetConstructors();
            _constructor = constructors.FirstOrDefault(c => c.GetParameters().Length == 0)
                ?? constructors.Where(c => c.GetParameters().All(p => p.Name is not null && names.ContainsKey(p.Name))).MaxBy(c => c.GetParameters().Length);
            if (_constructor is not null) _parameters = [.. _constructor.GetParameters().Select(p => (names[p.Name!], p))];
        }

        public Dictionary<string, object?> ToDictionary(object x, bool camelCase)
        {
            if (_readable.Count == 0) throw new RojsonException($"unsupported type: {_type}");
            var d = new Dictionary<string, object?>(_readable.Count);
            foreach (var (name, camel, p) in _readable)
            {
                if (!d.TryAdd(camelCase ? camel : name, p.GetValue(x))) throw new RojsonException($"{_type.Name} has two properties named {name}");
            }
            return d;
        }

        public object FromDictionary(Dictionary<string, object?> d)
        {
            string name = "";
            try
            {
                object x;
                var usedNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                var usedKeys = new HashSet<string>();
                var assigned = new HashSet<PropertyInfo>();
                if (_constructor is null)
                {
                    if (!_type.IsValueType) throw new RojsonException($"{_type.Name} needs a public constructor whose parameters have the same names as its properties");
                    x = Activator.CreateInstance(_type)!;
                }
                else
                {
                    var args = new object?[_parameters.Length];
                    for (int i = 0; i < args.Length; i++)
                    {
                        ParameterInfo p = _parameters[i].Parameter;
                        usedNames.Add(name = _parameters[i].Name);
                        string? key = d.ContainsKey(name) ? name : d.Keys.FirstOrDefault(k => k.Equals(name, StringComparison.OrdinalIgnoreCase));
                        if (key is not null) usedKeys.Add(key);
                        args[i] = key is not null ? ConvertTo(d[key], p.ParameterType)
                            : p.HasDefaultValue ? p.DefaultValue : p.ParameterType.IsValueType ? Activator.CreateInstance(p.ParameterType) : null;
                    }
                    name = "";
                    x = _constructor.Invoke(args);
                }
                foreach (var (k, v) in d)
                {
                    if (usedKeys.Contains(k)) continue;
                    name = k;
                    bool used = usedNames.Contains(k);
                    if (!_writable.TryGetValue(k, out var p) && !used) continue;
                    if (used || !assigned.Add(p!)) throw new RojsonException("two fields for the same property");
                    p!.SetValue(x, ConvertTo(v, p.PropertyType));
                }
                return x;
            }
            catch (TargetInvocationException e)
            {
                throw new RojsonException($"{_type.Name} rejected the values", e.InnerException);
            }
            catch (RojsonException e) when (name != "")
            {
                throw new RojsonException($"{_type.Name}.{name}: {e.Message}", e);
            }
        }
    }
}
