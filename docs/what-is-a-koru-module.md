# What is a Koru module?

Imagine opening someone's profile and finding just one line.

```koru
pub tor depart {}
```

You know how to call them. What would you ask them?

> **Night Owl**\
> I find the last train home.
>
> **Looking for**\
> A station and a departure time.
>
> **Something you should know about me**\
> My days don't always end at midnight.
>
> **Ask me about**\
> Connections and holidays.

Suppose it's Friday night and the clock has just rolled over to Saturday.
Where would you look for the 00:15 train? On this railway, you might find it
in Friday's timetable as **24:15**.

That convention is part of what the person who wrote the module knows.
You can call `depart()` without knowing it. You'll want to know it before
you plan a connection.

A Koru module gives a name to a set of operations. It can also carry the
author's account of what those operations mean, teach you when you use
them, and take part in compiling the program that calls them.

## Meet Night Owl

Put these three files in a fresh directory outside the compiler checkout.
Run the commands there with `koruc` on your path. This little example
prints one fixed departure so you can see exactly when the program runs.

**rail.k**

```koru
import std/identity

std/identity:profile {
    "name": "Service calendar",
    "about": "I assign trains to service days."
}

std/identity:teach(service-day) {
    A service day can run past midnight.
    Look for 24:15 on yesterday's timetable for a 00:15 departure.
}
```

**owl.k**

```koru
import std/io
import std/identity
import app/rail

std/identity:profile {
    "name": "Night Owl",
    "about": "I find the last train home.",
    "looking-for": "A station and a departure time.",
    "tip": "My days don't always end at midnight.",
    "on-connections": "depart",
    "requires-connections": "app/rail:service-day"
}

std/identity:teach(connections) {
    Check the service day of both trains before planning a connection.
    Allow time to change platforms.
}

std/identity:teach(holidays) { Check for a special holiday timetable. }

pub tor depart {}
depart = std/io:print.ln("23:42")
```

**trip.k**

```koru
import app/owl
```

Run `koruc trip.k learn`. You'll meet both modules and see the lessons
they offer. Night Owl can introduce you to the calendar because it imports
`app/rail`. The calendar owns the explanation of a service day.

Now add one line to **trip.k**.

```koru
app/owl:depart()
```

Run `koruc trip.k learn` again. Look for `For app/owl:depart`.
Under the location of your call you'll see two previews, in order.

```text
  app/rail:service-day  A service day can run past midnight.
  app/owl:connections  Check the service day of both trains before planning a connection.
```

The author chose that order. In the profile, `on-connections` names the
operation that brings up the lesson. `requires-connections` names the lesson
to read first. The holiday lesson stays in the list until you ask for it.

```sh
koruc trip.k learn app/owl:connections
koruc trip.k learn holidays
koruc trip.k explain identity json app/owl
```

The first command gives you both full lessons, including the 24:15 example.
The second searches the author's words. The third gives a tool the fields
and lessons it needs to draw a profile like the one above. You can add
your own string fields, such as a website or a favourite colour.

Try changing `"depart"` in the profile to `"deaprt"`. The lesson is still
searchable, but the call no longer brings it up. Operation names here are
matched as text. Restore the spelling before continuing.

Only now run the program.

```sh
koruc trip.k
./a.out
```

It prints `23:42`.

## What can a call mean?

A `tor` declares an operation. Night Owl implements `depart` with a flow.
Another module can implement an operation by transforming the caller's
program during compilation. Here's a [working example](../tests/regression/600_STDLIB/690_STORE/690_378_explain_prints_elaborated_output/input.k)
from the store module's tests.

```koru
std/store:new(body, capacity: 4) { left: i64, right: i64 }

std/store:insert(body) { left: 10, right: 20 }
```

Open [store.insert.kz](../koru_std/store.insert.kz) and look for
`[transform]proc insert|zig`. That's the compiler plugin. The compiler
discovers it in the imported module and supplies the invocation and the
program around it. The implementation rewrites the call to an operation
generated specifically for the store named `body`. In that example,
`koruc input.k explain` shows the result.

```koru
~input:__store_insert_body(left: 10, right: 20, __site_line: 17)
```

Where did that explanation come from? The store module supplies another
tor, [explain-store](../koru_std/store.explain.kz). Its `[comptime|explainer]`
annotation tells the compiler to include it when gathering reports.
It runs the transforms on a copy of the program and reports what changed.
A module author can supply both the transformation and a way to inspect it.

## What do you need, and who needs it?

Two modules can ask for the same library for entirely different reasons.
Consider SQLite.

A developer wants a searchable history of compiler errors. The
`koru/compiler/sqlite` module subscribes to diagnostics and asks for
SQLite when building the compiler backend for this project.

```koru
std/compiler:requires {
    exe.linkLibC();
    exe.linkSystemLibrary("sqlite3");
}
```

The compiler can write a diagnostic to a database even when the program
fails to compile. The [diagnostic regression](../tests/regression/200_COMPILER_FEATURES/220_COMPILATION/220_052_diag_bus_sqlite_sink/post.sh)
checks for that row. The module opts into a SQLite writer implemented in
the compiler.

Now suppose Night Owl needs to read a timetable database on the passenger's
machine. The SQLite bindings in `koru-libs/sqlite3` ask for SQLite when
building the finished program.

```koru
std/build:requires {
    exe.linkSystemLibrary("sqlite3");
    exe.linkLibC();
}
```

Both `requires` operations are themselves tors. Each takes a source block.
The [compiler](../src/compiler_requires.zig) walks the imports and collects
the blocks separately for `build_backend.zig` and `build_output.zig`.

A third declaration, `std/deps:requires.system`, can tell the tools how
to check whether SQLite is installed and which packages provide it.

In a project importing either SQLite module, try `koruc main.k learn sqlite3`
with your entry filename. Each matching requirement identifies its owner,
purpose and source location. Use `koruc main.k at <hash>` with the printed
hash to find the declaration. Build blocks contain Zig instructions. Their
presence tells you what the author requested. Inspect the built binaries to
verify what actually linked.

## What fits inside a name?

Writing a module is a kind of **semantic compression**. The caller can say
`depart()` and leave the details of railway calendars to someone who knows
them. When the caller needs to understand why Saturday's train appears on
Friday's timetable, the author can put that knowledge in the module too.

In Koru, even [learn](../koru_std/learn.kz) and [explain](../koru_std/explain.kz)
are operations supplied by modules.
