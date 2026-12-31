export type Path = string;
export type MaybePromise<T> = T | Promise<T>;

/** Function that receives each key and value, or the list of field names to keep. */
export type Replacer = ((this: any, key: string, value: any) => any) | readonly string[] | null;
export type Reviver = ((this: any, key: string, value: any) => any) | null;

export interface StringifyOptions {
  /** Compress when that makes the output smaller. Default: true. */
  compress?: boolean;
}

export interface LimitOptions {
  /** Largest number of values to open. Default: 262,144 plus 8 per byte received, up to 50,000,000. */
  maxValues?: number;
  /** Largest size after decompression, in bytes. Default: 16 MiB plus 64 per byte received, up to 1 GiB. */
  maxBytes?: number;
}

export interface ParseOptions extends LimitOptions {
  /** Open only these fields of the outermost object, or list of objects. */
  fields?: readonly string[] | null;
  /** Return dates as Date instead of text. */
  typed?: boolean;
}

export interface PackOptions {
  /** Hashes the receiver already has. When given, all other blobs travel with the document. */
  known?: Iterable<string> | null;
  /** Smallest size, in bytes, of a Uint8Array sent as a hash. Default: 1024. */
  minSize?: number;
  replacer?: Replacer;
}

/** Blobs by hash: a Map, or any object with get and set. */
export interface BlobStore {
  get(hash: string): MaybePromise<Uint8Array | null | undefined>;
  set(hash: string, bytes: Uint8Array): unknown;
}

export type Operation =
  | { op: "add" | "replace" | "test"; path: Path; value: any }
  | { op: "remove"; path: Path }
  | { op: "move" | "copy"; from: Path; path: Path };

export type Bytes = Uint8Array | ArrayBuffer;

export class ROJSONError extends Error {}

export class MissingBlobsError extends Error {
  constructor(hashes: string[]);
  /** Hashes to request from the sender. */
  hashes: string[];
}

/** Convert a value to ROJSON bytes. In browsers, use stringifyAsync to compress. */
export function stringify(value: unknown, replacer?: Replacer, options?: StringifyOptions): Uint8Array<ArrayBuffer>;
/** Convert a value to ROJSON bytes, compressing in browsers too. */
export function stringifyAsync(value: unknown, replacer?: Replacer, options?: StringifyOptions): Promise<Uint8Array<ArrayBuffer>>;
/** Convert ROJSON bytes back to a value. */
export function parse<T = any>(bytes: Bytes, reviver?: Reviver, options?: ParseOptions): T;

/** Write a stream: each call returns the bytes to send or append. */
export class StreamWriter {
  constructor(options?: { append?: boolean });
  write(records: readonly unknown[]): Uint8Array<ArrayBuffer>;
}

/** Read a stream record by record. */
export function readStream<T = any>(
  source: Uint8Array | ReadableStream<Uint8Array> | Iterable<Uint8Array> | AsyncIterable<Uint8Array>,
  options?: ParseOptions,
): AsyncGenerator<T, void, undefined>;

/** Value at a JSON Pointer, RFC 6901. */
export function pointer<T = any>(doc: unknown, path: Path, fallback?: T): T;
/** Compare content, ignoring the order of fields. */
export function equals(a: unknown, b: unknown): boolean;
/** Apply a JSON Patch, RFC 6902, and return a new document. */
export function patch<T = any>(doc: unknown, operations: readonly Operation[]): T;
/** JSON Patch that turns a into b. */
export function diff(a: unknown, b: unknown): Operation[];
/** Apply a JSON Merge Patch, RFC 7396, and return a new document. */
export function mergePatch<T = any>(doc: unknown, change: unknown): T;
/** JSON Merge Patch that turns a into b. */
export function mergeDiff(a: unknown, b: unknown): any;

/** Like stringify, but each large Uint8Array travels as a 32-byte hash. */
export function pack(value: unknown, store: BlobStore, options?: PackOptions): Promise<Uint8Array<ArrayBuffer>>;
/** Open what pack wrote. Throws MissingBlobsError if store lacks a blob. */
export function unpack<T = any>(bytes: Bytes, store: BlobStore, options?: LimitOptions & { typed?: boolean }): Promise<T>;
/** Answer a request for blobs. */
export function packBlobs(hashes: Iterable<string>, store: BlobStore): Promise<Uint8Array<ArrayBuffer>>;
/** Save the blobs written by packBlobs. */
export function addBlobs(bytes: Bytes, store: BlobStore, options?: LimitOptions): Promise<void>;
/** Blobs kept by the browser between visits. */
export function blobCache(name?: string): BlobStore;

declare const ROJSON: {
  stringify: typeof stringify;
  stringifyAsync: typeof stringifyAsync;
  parse: typeof parse;
  StreamWriter: typeof StreamWriter;
  readStream: typeof readStream;
  pointer: typeof pointer;
  equals: typeof equals;
  patch: typeof patch;
  diff: typeof diff;
  mergePatch: typeof mergePatch;
  mergeDiff: typeof mergeDiff;
  pack: typeof pack;
  unpack: typeof unpack;
  packBlobs: typeof packBlobs;
  addBlobs: typeof addBlobs;
  blobCache: typeof blobCache;
};
export default ROJSON;
