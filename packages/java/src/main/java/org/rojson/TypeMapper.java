package org.rojson;

import java.lang.reflect.Array;
import java.lang.reflect.Constructor;
import java.lang.reflect.Field;
import java.lang.reflect.GenericArrayType;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.lang.reflect.Modifier;
import java.lang.reflect.ParameterizedType;
import java.lang.reflect.RecordComponent;
import java.lang.reflect.Type;
import java.lang.reflect.WildcardType;
import java.math.BigDecimal;
import java.math.BigInteger;
import java.nio.ByteBuffer;
import java.time.DateTimeException;
import java.time.Duration;
import java.time.Instant;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.LocalTime;
import java.time.OffsetDateTime;
import java.time.Period;
import java.time.ZoneOffset;
import java.time.ZonedDateTime;
import java.time.temporal.Temporal;
import java.time.temporal.TemporalAmount;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collection;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.UUID;

final class TypeMapper {
    private TypeMapper() {
    }

    static Object simplify(Object x) {
        if (x == null || x instanceof String || x instanceof Long || x instanceof Double || x instanceof Boolean
                || x instanceof Map || x instanceof List || x instanceof byte[]) {
            return x;
        }
        if (x instanceof Integer || x instanceof Short || x instanceof Byte) {
            return ((Number) x).longValue();
        }
        if (x instanceof Float) {
            return Double.valueOf(x.toString());
        }
        if (x instanceof BigInteger i) {
            return i.bitLength() < 64 ? (Object) i.longValue() : i;
        }
        if (x instanceof BigDecimal d) {
            double y = d.doubleValue();
            if (Double.isInfinite(y) || new BigDecimal(Double.toString(y)).compareTo(d) != 0) {
                throw new RojsonException("BigDecimal has more digits than a double can hold: write it as text, " + d);
            }
            return y;
        }
        if (x instanceof CharSequence || x instanceof Character || x instanceof UUID || x instanceof LocalDate
                || x instanceof TemporalAmount) {
            return x.toString();
        }
        if (x instanceof Enum<?> e) {
            return e.name();
        }
        if (x instanceof Optional<?> o) {
            return simplify(o.orElse(null));
        }
        if (x instanceof Instant i) {
            return formatDateTime(LocalDateTime.ofInstant(i, ZoneOffset.UTC)) + "Z";
        }
        if (x instanceof LocalDateTime d) {
            return formatDateTime(d);
        }
        if (x instanceof OffsetDateTime d) {
            return formatDateTime(d.toLocalDateTime()) + d.getOffset();
        }
        if (x instanceof ZonedDateTime d) {
            return formatDateTime(d.toLocalDateTime()) + d.getOffset();
        }
        if (x.getClass().getName().equals("java.sql.Date") || x.getClass().getName().equals("java.sql.Time")) {
            return x.toString();
        }
        if (x instanceof java.util.Date d) {
            return simplify(d.toInstant());
        }
        if (x instanceof Temporal) {
            return x.toString();
        }
        if (x instanceof Object[] a) {
            return Arrays.asList(a);
        }
        if (x.getClass().isArray()) {
            int n = Array.getLength(x);
            List<Object> l = new ArrayList<>(n);
            for (int i = 0; i < n; i++) {
                l.add(Array.get(x, i));
            }
            return l;
        }
        if (x instanceof ByteBuffer b) {
            byte[] c = new byte[b.remaining()];
            b.duplicate().get(c);
            return c;
        }
        if (x instanceof Collection<?> c) {
            return new ArrayList<>(c);
        }
        if (x instanceof Iterable<?> it) {
            List<Object> l = new ArrayList<>();
            it.forEach(l::add);
            return l;
        }
        return CLASSES.get(x.getClass()).toMap(x);
    }

    private static String formatDateTime(LocalDateTime d) {
        LocalTime t = d.toLocalTime();
        String s = t.toString();
        return d.toLocalDate() + "T" + (s.length() == 5 ? s + ":00" : s);
    }

    static Object convert(Object x, Type t) {
        if (t instanceof WildcardType w) {
            return convert(x, w.getUpperBounds()[0]);
        }
        if (t instanceof GenericArrayType a) {
            return toArray(x, a.getGenericComponentType());
        }
        Class<?> c = t instanceof Class<?> k ? k : t instanceof ParameterizedType p ? (Class<?>) p.getRawType() : Object.class;
        if (c == Optional.class) {
            return Optional.ofNullable(convert(x, typeArgument(t, 0)));
        }
        if (c == Object.class) {
            return x;
        }
        if (x == null) {
            if (c.isPrimitive()) {
                throw new RojsonException("null does not fit in " + c.getName());
            }
            return null;
        }
        try {
            Object r = convertValue(x, t, c);
            if (r != null) {
                return r;
            }
        } catch (ArithmeticException | IllegalArgumentException | DateTimeException e) {
            throw new RojsonException(describe(x) + " does not fit in " + c.getName(), e);
        }
        throw new RojsonException(describe(x) + " does not fit in " + c.getName());
    }

    private static String describe(Object x) {
        String s = x instanceof byte[] ? "byte[]" : x instanceof Map ? "object" : x instanceof List ? "list" : String.valueOf(x);
        return s.length() > 60 ? s.substring(0, 60) + "..." : s;
    }

    private static BigInteger parseInteger(String s) {
        if (s.length() > 4301) {
            throw new RojsonException("integer with more than 4300 digits");
        }
        return new BigInteger(s);
    }

    private static BigDecimal parseDecimal(String s) {
        BigDecimal x = s.length() > 4400 ? null : new BigDecimal(s);
        if (x == null || Math.abs((long) x.scale()) > 4300) {
            throw new RojsonException("decimal with more than 4300 places");
        }
        return x;
    }

    private static Type typeArgument(Type t, int i) {
        return t instanceof ParameterizedType p ? p.getActualTypeArguments()[i] : Object.class;
    }

    @SuppressWarnings({"unchecked", "rawtypes"})
    private static Object convertValue(Object x, Type t, Class<?> c) {
        if (x instanceof Long n) {
            return c == long.class || c == Long.class || c == Number.class ? n : c == int.class || c == Integer.class ? (Object) Math.toIntExact(n)
                    : c == short.class || c == Short.class ? (Object) new BigInteger(n.toString()).shortValueExact()
                    : c == byte.class || c == Byte.class ? (Object) new BigInteger(n.toString()).byteValueExact()
                    : c == double.class || c == Double.class ? exact(n, n.doubleValue()) : c == float.class || c == Float.class ? exact(n, n.floatValue())
                    : c == BigInteger.class ? BigInteger.valueOf(n) : c == BigDecimal.class ? BigDecimal.valueOf(n) : null;
        }
        if (x instanceof Double n) {
            return c == double.class || c == Double.class || c == Number.class ? n : c == float.class || c == Float.class ? (Object) n.floatValue()
                    : c == BigDecimal.class ? new BigDecimal(n.toString()) : null;
        }
        if (x instanceof BigInteger n) {
            return c == BigInteger.class || c == Number.class ? n : c == BigDecimal.class ? new BigDecimal(n) : null;
        }
        if (x instanceof Boolean) {
            return c == boolean.class || c == Boolean.class ? x : null;
        }
        if (x instanceof byte[] b) {
            return c == byte[].class ? b : c == ByteBuffer.class ? ByteBuffer.wrap(b) : null;
        }
        if (x instanceof String s) {
            if (c == String.class || c == CharSequence.class) {
                return s;
            }
            if (c.isEnum()) {
                return Enum.valueOf((Class) c, s);
            }
            return c == UUID.class ? UUID.fromString(s) : c == LocalDate.class ? LocalDate.parse(s) : c == LocalTime.class ? LocalTime.parse(s)
                    : c == LocalDateTime.class ? LocalDateTime.parse(s.replace(' ', 'T'))
                    : c == OffsetDateTime.class ? OffsetDateTime.parse(s.replace(' ', 'T'))
                    : c == ZonedDateTime.class ? ZonedDateTime.parse(s.replace(' ', 'T'))
                    : c == Instant.class ? OffsetDateTime.parse(s.replace(' ', 'T')).toInstant()
                    : c == java.util.Date.class ? java.util.Date.from(OffsetDateTime.parse(s.replace(' ', 'T')).toInstant())
                    : c == Duration.class ? Duration.parse(s) : c == Period.class ? Period.parse(s)
                    : c == BigDecimal.class ? parseDecimal(s) : c == BigInteger.class ? parseInteger(s)
                    : (c == char.class || c == Character.class) && s.length() == 1 ? (Object) s.charAt(0) : null;
        }
        if (x instanceof List<?> l) {
            if (c.isArray()) {
                return toArray(l, c.getComponentType());
            }
            Collection<Object> out = c.isAssignableFrom(ArrayList.class) ? new ArrayList<>(l.size())
                    : c.isAssignableFrom(LinkedHashSet.class) ? new LinkedHashSet<>() : null;
            if (out != null) {
                for (Object y : l) {
                    out.add(convert(y, typeArgument(t, 0)));
                }
            }
            return out;
        }
        Map<String, Object> m = (Map<String, Object>) x;
        if (c.isAssignableFrom(LinkedHashMap.class)) {
            Type keyType = t instanceof ParameterizedType ? typeArgument(t, 0) : String.class, valueType = t instanceof ParameterizedType ? typeArgument(t, 1) : Object.class;
            Map<Object, Object> out = new LinkedHashMap<>();
            for (Map.Entry<String, Object> e : m.entrySet()) {
                Object k = keyType == Integer.class || keyType == Long.class ? convert(Long.valueOf(e.getKey()), keyType) : convert(e.getKey(), keyType);
                out.put(k, convert(e.getValue(), valueType));
            }
            return out;
        }
        return c.isInterface() || c.isPrimitive() || c.getName().startsWith("java.") ? null : CLASSES.get(c).fromMap(m);
    }

    private static Number exact(long n, Number y) {
        if (y instanceof Float ? (long) y.floatValue() != n : (long) y.doubleValue() != n) {
            throw new ArithmeticException("would lose precision");
        }
        return y;
    }

    private static Object toArray(Object x, Type t) {
        if (x == null) {
            return null;
        }
        if (!(x instanceof List<?> l)) {
            throw new RojsonException(describe(x) + " is not a list");
        }
        Class<?> c = t instanceof Class<?> k ? k : (Class<?>) ((ParameterizedType) t).getRawType();
        Object out = Array.newInstance(c, l.size());
        int i = 0;
        for (Object y : l) {
            Array.set(out, i++, convert(y, t));
        }
        return out;
    }

    private static final ClassValue<ClassInfo> CLASSES = new ClassValue<>() {
        @Override
        protected ClassInfo computeValue(Class<?> c) {
            return new ClassInfo(c);
        }
    };

    private interface Getter {
        Object get(Object owner) throws ReflectiveOperationException;
    }

    private interface Setter {
        void set(Object owner, Object value) throws ReflectiveOperationException;
    }

    private record Target(Type type, Setter setter) {
    }

    private static final class ClassInfo {
        final Class<?> c;
        final Map<String, Getter> getters = new LinkedHashMap<>();
        final Map<String, Target> targets = new LinkedHashMap<>();
        final RecordComponent[] components;
        Constructor<?> constructor;

        ClassInfo(Class<?> c) {
            this.c = c;
            components = c.getRecordComponents();
            if (c.getName().startsWith("java.") || c.isSynthetic()) {
                return;
            }
            try {
                if (components != null) {
                    Class<?>[] types = new Class<?>[components.length];
                    for (int i = 0; i < components.length; i++) {
                        types[i] = components[i].getType();
                        Method m = components[i].getAccessor();
                        m.setAccessible(true);
                        getters.put(components[i].getName(), m::invoke);
                    }
                    constructor = c.getDeclaredConstructor(types);
                    constructor.setAccessible(true);
                    return;
                }
                for (Field f : c.getFields()) {
                    if (!Modifier.isStatic(f.getModifiers()) && !Modifier.isTransient(f.getModifiers())) {
                        f.setAccessible(true);
                        getters.put(f.getName(), f::get);
                        if (!Modifier.isFinal(f.getModifiers())) {
                            targets.put(f.getName(), new Target(f.getGenericType(), f::set));
                        }
                    }
                }
                Method[] methods = c.getMethods();
                Arrays.sort(methods, Comparator.comparing(Method::getName));
                for (Method m : methods) {
                    String s = m.getName();
                    int prefixLength = s.startsWith("get") || s.startsWith("set") ? 3 : s.startsWith("is") && m.getReturnType() == boolean.class ? 2 : 0;
                    if (prefixLength == 0 || s.length() == prefixLength || Modifier.isStatic(m.getModifiers()) || m.getDeclaringClass() == Object.class
                            || m.isSynthetic()) {
                        continue;
                    }
                    String name = Character.toLowerCase(s.charAt(prefixLength)) + s.substring(prefixLength + 1);
                    if (s.startsWith("set") && m.getParameterCount() == 1) {
                        m.setAccessible(true);
                        targets.put(name, new Target(m.getGenericParameterTypes()[0], m::invoke));
                    } else if (!s.startsWith("set") && m.getParameterCount() == 0 && m.getReturnType() != void.class) {
                        m.setAccessible(true);
                        getters.put(name, m::invoke);
                    }
                }
                for (Constructor<?> k : c.getDeclaredConstructors()) {
                    if (k.getParameterCount() == 0) {
                        k.setAccessible(true);
                        constructor = k;
                    }
                }
            } catch (ReflectiveOperationException | RuntimeException e) {
                throw new RojsonException("no access to " + c.getName() + ": in a module, open the package", e);
            }
        }

        Map<String, Object> toMap(Object x) {
            if (getters.isEmpty() && components == null) {
                throw new RojsonException("unsupported type: " + c.getName());
            }
            Map<String, Object> m = new LinkedHashMap<>();
            for (Map.Entry<String, Getter> entry : getters.entrySet()) {
                try {
                    m.put(entry.getKey(), entry.getValue().get(x));
                } catch (InvocationTargetException e) {
                    throw new RojsonException(c.getName() + "." + entry.getKey() + " failed", e.getCause());
                } catch (ReflectiveOperationException e) {
                    throw new RojsonException("no access to " + c.getName() + "." + entry.getKey(), e);
                }
            }
            return m;
        }

        Object fromMap(Map<String, Object> m) {
            if (constructor == null) {
                throw new RojsonException(c.getName() + " must be a record or have a constructor without parameters");
            }
            String name = "";
            try {
                if (components != null) {
                    Object[] args = new Object[components.length];
                    for (int i = 0; i < args.length; i++) {
                        name = components[i].getName();
                        Class<?> t = components[i].getType();
                        args[i] = m.containsKey(name) || !t.isPrimitive() ? convert(m.get(name), components[i].getGenericType())
                                : Array.get(Array.newInstance(t, 1), 0);
                    }
                    name = "";
                    return constructor.newInstance(args);
                }
                Object x = constructor.newInstance();
                for (Map.Entry<String, Object> e : m.entrySet()) {
                    Target d = targets.get(name = e.getKey());
                    if (d != null) {
                        d.setter.set(x, convert(e.getValue(), d.type));
                    }
                }
                return x;
            } catch (InvocationTargetException e) {
                throw new RojsonException(c.getName() + " rejected the values", e.getCause());
            } catch (ReflectiveOperationException e) {
                throw new RojsonException("cannot create " + c.getName(), e);
            } catch (RojsonException e) {
                throw name.isEmpty() ? e : new RojsonException(c.getSimpleName() + "." + name + ": " + e.getMessage(), e);
            }
        }
    }
}
