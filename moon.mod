name = "mizchi/actrun"

version = "0.32.0"

import {
  "moonbitlang/async@0.22.11",
  "mizchi/bitflow@0.4.3",
  "mizchi/bit_core@0.49.1",
  "mizchi/bit_diff@0.49.1",
  "mizchi/bit_lib@0.49.1",
  "mizchi/bit_osfs@0.49.1",
  "moonbitlang/x@0.5.9",
  "moonbitlang/quickcheck@0.15.1",
  "moonbit-community/yaml@0.0.10",
  "moonbit-community/toml@0.5.2",
  "mizchi/jq@0.2.3",
  "mizchi/wite@0.11.4",
  "mizchi/wit@0.4.1",
}

readme = "src/README.mbt.md"

repository = "https://github.com/mizchi/actrun"

license = "Apache-2.0"

keywords = [ "github-actions", "workflow", "runner", "ci" ]

description = "MVP GitHub Actions-compatible push CI runner with bitflow lowering, native execution, and bit workspace materialization."

preferred_target = "native"

source = "src"
