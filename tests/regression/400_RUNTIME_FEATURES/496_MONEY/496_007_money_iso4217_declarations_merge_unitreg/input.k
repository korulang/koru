// the ISO 4217 declaration block is unitreg:v1 text: it merges through
// std/quantity:unit-reg-decls and currencies resolve as currency axes.
import std/io
import std/quantity
import std/money

std/money:iso4217-decls(): iso
|> std/quantity:unit-reg-new(): r0
|> std/quantity:unit-reg-decls(reg: r0, source: iso)
    | exact reg |> std/quantity:unit-reg-get(reg, name: "NOK")
        | exact kind |> std/io:print.ln("{{ kind:s }}") |> std/io:free(content: kind) |> std/io:free(content: reg) |> std/io:free(content: iso)
        | undeclared-axis |> std/io:print.ln("undeclared-axis") |> std/io:free(content: reg) |> std/io:free(content: iso)
        | bad |> std/io:print.ln("get:bad") |> std/io:free(content: reg) |> std/io:free(content: iso)
    | dup |> std/io:print.ln("dup") |> std/io:free(content: iso)
    | bad |> std/io:print.ln("bad") |> std/io:free(content: iso)
