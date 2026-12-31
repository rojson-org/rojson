# ROJSON for JavaScript

ROJSON stores and transports data in `.rojson` files. Each field name is written once, and you can open only the fields you need. The package is a single file with no dependencies, for Node.js 22 or later and current browsers.

```sh
npm install @rojson-org/rojson
```

```js
import ROJSON from "@rojson-org/rojson";

const bytes = ROJSON.stringify([{ id: 1, name: "Kelly" }, { id: 2, name: "Lucas" }]);

ROJSON.parse(bytes);
ROJSON.parse(bytes, null, { fields: ["id"] });
```

In browsers, `stringify` does not compress. Use `await ROJSON.stringifyAsync(value)` to compress there.

The types are in `rojson.d.mts`. The full list of functions is at <https://rojson.org/javascript>.

Tests: `npm test`.

## License

[MIT](LICENSE)
