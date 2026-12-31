#!/bin/sh
set -eu

repo=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
build_dir="$repo/build/Bench104"
mkdir -p "$build_dir"
cat > "$build_dir/main.swift" <<'SWIFT'
import Foundation

func elapsed(_ body: () -> Int) -> Double {
  let start = DispatchTime.now().uptimeNanoseconds
  let checksum = body()
  let end = DispatchTime.now().uptimeNanoseconds
  // Keep the work observable so the optimizer cannot erase the loop.
  print("checksum=\(checksum)", terminator: " ")
  return Double(end - start) / 1_000_000
}

func run(_ label: String, query: String, haystack: String, samples: Int = 7, repeats: Int = 16) {
  let matcher = ASCIILiteralMatcher(query)!
  let bytes = haystack.utf8.count
  print("\n\(label): bytes=\(bytes), repeats=\(repeats), samples=\(samples)")
  for (name, check) in [
    ("matcher", { () -> Bool in matcher.contains(in: haystack) ?? false }),
    ("Foundation", { () -> Bool in haystack.range(of: query, options: .caseInsensitive) != nil }),
  ] {
    _ = check() // warmup
    var times: [Double] = []
    for _ in 0..<samples {
      times.append(elapsed { var hits = 0; for _ in 0..<repeats { if check() { hits += 1 } }; return hits })
    }
    times.sort()
    let ms = times.map { String(format: "%.2f", $0) }.joined(separator: ",")
    let median = String(format: "%.2f", times[times.count / 2])
    print("\(name): samples_ms=[\(ms)] median_ms=\(median)")
  }
}

let unit = String(repeating: "alpha beta gamma delta; ", count: 32_768) // 786,432 ASCII bytes
run("ASCII late hit", query: "MaccyXT sentinel", haystack: unit + " MaccyXT sentinel", repeats: 16)
run("ASCII miss", query: "MaccyXT absent", haystack: unit, repeats: 16)
// Non-ASCII forces the real matcher's Foundation fallback; this is a sanity
// timing only, not a comparison of the ASCII fast path.
let unicode = String(repeating: "naïve café; ", count: 32_768)
let unicodeMatcher = ASCIILiteralMatcher("café")
precondition(unicodeMatcher == nil)
precondition(unicode.range(of: "café", options: .caseInsensitive) != nil)
print("\nUnicode fallback sanity: nonASCII=true, Foundation_hit=true")
SWIFT

cd "$repo"
swiftc -O Maccy/ASCIILiteralMatcher.swift "$build_dir/main.swift" -o "$build_dir/search-matcher-bench"
"$build_dir/search-matcher-bench"
