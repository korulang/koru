// Adjacent unsigned bytes form a little-endian word at an unaligned offset.
// A skipped byte and a wider element must retain their original meanings.
import std/io
import std/grid

std/grid:new(g, size: 8) { b: 0[u8], w: 0[u16] }
std/grid:slice(bytes) { g.b }
std/grid:slice(wide) { g.w }

pub tor word { v: u64 } -> u64
word -> v

pub tor read { i: usize } -> u64
read = word(v: @as(u64, bytes[i]) + (@as(u64, bytes[i + 1]) << 8) + (@as(u64, bytes[i + 2]) << 16) + (@as(u64, bytes[i + 3]) << 24)): n -> n

pub tor short { i: usize } -> u64
short = word(v: @as(u64, bytes[i]) + (@as(u64, bytes[i + 1]) << 8)): n -> n

pub tor full { i: usize } -> u64
full = word(v: @as(u64, bytes[i]) + (@as(u64, bytes[i + 1]) << 8) + (@as(u64, bytes[i + 2]) << 16) + (@as(u64, bytes[i + 3]) << 24) + (@as(u64, bytes[i + 4]) << 32) + (@as(u64, bytes[i + 5]) << 40) + (@as(u64, bytes[i + 6]) << 48) + (@as(u64, bytes[i + 7]) << 56)): n -> n

pub tor gap { i: usize } -> u64
gap = word(v: @as(u64, bytes[i]) + (@as(u64, bytes[i + 2]) << 8)): n -> n

pub tor pair { i: usize } -> u64
pair = word(v: @as(u64, wide[i]) + (@as(u64, wide[i + 1]) << 8)): n -> n

std/grid:stored { bytes[1]: 1, bytes[2]: 2, bytes[3]: 3, bytes[4]: 4, bytes[7]: 128, wide[1]: 300, wide[2]: 2 }
    |> read(i: 1): a
    |> gap(i: 1): b
    |> pair(i: 1): c
    |> short(i: 6): d
    |> full(i: 0): e
    |> std/io:print.ln("{{ a:d }} {{ b:d }} {{ c:d }} {{ d:d }} {{ e:d }}")
