"""Small library compiler for a Rust expression with a scalar tor signature."""
import json
import subprocess
import sys

with open(sys.argv[1]) as request:
    proc = json.load(request)
args = ", ".join(f"{arg['name']}: {arg['type']}" for arg in proc["params"])
source = f"""#![no_std]
#[no_mangle]
pub extern "C" fn {proc['symbol']}({args}) -> {proc['result']} {{
    {proc['body']}
}}
"""
subprocess.run(["rustc", "--crate-type=lib", "-O", "--emit=obj", "-o", sys.argv[2], "-"],
               input=source, text=True, check=True)
