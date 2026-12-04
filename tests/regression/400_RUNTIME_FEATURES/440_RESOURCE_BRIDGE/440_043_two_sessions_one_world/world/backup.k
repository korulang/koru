tor backup { src: string, dst: string }
backup = read(path: src)
| ok t |> write(path: dst, text: t)