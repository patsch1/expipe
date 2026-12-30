# Cookbook

Examples for expipe that you can copy and change. They assume that you know Unix
pipelines. They do not assume that you know Elixir.

In the examples, the text before the first `|>` is an ordinary shell command,
and everything after it is Elixir. Type the line at an interactive Zsh prompt
with the plugin loaded. The key **§** inserts ` |> `, and Enter runs the line.
In a script, or in a shell without the plugin, use the command `expipe` and
quote the expression:

```text
cat hosts.txt | expipe 'lines() |> Enum.uniq() |> length()'
```

This form is also the way to save a result or to pass it to another command; see
example 42.

Only standard Elixir is used, plus the three helpers of expipe: `lines()`,
`json()` and `to_json()`.

- [Elixir for people coming from Bash, awk, jq or Python](#elixir-for-people-coming-from-bash-awk-jq-or-python)
- [Getting started](#getting-started)
- [Developer workflows](#developer-workflows)
- [Platform engineering and operations](#platform-engineering-and-operations)
- [More advanced Elixir](#more-advanced-elixir)
- [Things that surprise newcomers](#things-that-surprise-newcomers)
- [When to use something else](#when-to-use-something-else)
- [The data, and how the examples are tested](#the-data-and-how-the-examples-are-tested)

## Elixir for people coming from Bash, awk, jq or Python

**The pipe passes a value as the first argument.** `x |> String.split(",")`
means `String.split(x, ",")`. A Unix pipe connects two processes with a stream
of bytes. The Elixir pipe calls the next function with a complete value, which
can be a string, a number, a list or a map. The value that enters the first
stage is the whole output of the shell command, as one string.

**Functions live in modules.** Two modules carry most examples:
[`String`](https://hexdocs.pm/elixir/String.html) for text and
[`Enum`](https://hexdocs.pm/elixir/Enum.html) for lists and maps. Nothing is
changed in place; each function returns a new value.

**Small functions are written in two ways.** `fn x -> x * 2 end` is an anonymous
function, like `lambda x: x * 2` in Python. `&(&1 * 2)` is a short form of the
same; `&1` is the first argument. `&String.upcase/1` refers to an existing
function by its name and its number of arguments.

**Lists, tuples and maps.** `["web", "db"]` is a list. `{"web", 3}` is a tuple, a
fixed group of values. `%{"web" => 3}` is a map, like a `dict` or a JSON object.
`map["web"]` reads a key and gives `nil` if it is missing. When `Enum` walks
through a map, each element is a tuple `{key, value}`.

**Strings use double quotes.** They are UTF-8 text (Elixir calls such a value a
*binary*). `"#{name}: #{count}"` inserts values, and `<>` joins two strings.
Single quotes mean something else in Elixir; do not use them for text.

**Pattern matching takes values apart.** `fn {name, count} -> ... end` accepts a
tuple and names its two parts. A function can have several patterns, separated
by `;` on one line, and the first one that fits is used:
`fn "" -> 0; text -> String.length(text) end`.

**How results print.** A string is printed as text. Every other value is printed
the way Elixir writes it: `["web", "db"]`, `{"web", 3}`, `%{"web" => 3}`.

Some equivalents. In the first six rows the Elixir input is a list of lines, as
`lines()` returns it:

| Task | Elixir | Elsewhere |
| --- | --- | --- |
| keep some lines | `Enum.filter(&String.contains?(&1, "ERROR"))` | `grep -F ERROR` |
| second field | `Enum.map(&Enum.at(String.split(&1), 1))` | `awk '{print $2}'` |
| count equal lines | `Enum.frequencies()` | `sort \| uniq -c` |
| unique, first seen first | `Enum.uniq()` | `awk '!seen[$0]++'` |
| sum of whole numbers | `Enum.map(&String.to_integer/1) \|> Enum.sum()` | `awk '{s += $1} END {print s}'` |
| sum with decimals | `Enum.map(&elem(Float.parse(&1), 0)) \|> Enum.sum()` | the same |
| field of every JSON item | `json() \|> Enum.map(& &1["name"])` | `jq 'map(.name)'` |
| the same, as plain lines | `json() \|> Enum.map_join("\n", & &1["name"])` | `jq -r '.[].name'` |
| list inside an object | `json() \|> Map.fetch!("items") \|> Enum.map(& &1["name"])` | `jq '[.items[].name]'` |
| keep some items | `json() \|> Enum.filter(&(&1["status"] == "up"))` | `jq 'map(select(.status == "up"))'` |
| group items | `json() \|> Enum.group_by(& &1["status"])` (a map) | `jq 'group_by(.status)'` (a list of lists) |
| nested field | `json() \|> get_in(["spec", "replicas"])` | `jq '.spec.replicas'` |
| join | `Enum.join(",")` | Python: `",".join(items)` |
| change every element | `Enum.map(fn x -> x * 2 end)` | Python: `[x * 2 for x in items]` |

Three differences to jq and awk:

- `String.to_integer/1` stops with an error at `3.50`, which awk accepts. See
  [example 17](#17-sum-and-average-of-a-csv-column) for numbers of both kinds.
- A JSON `null` becomes `nil`, and `"#{nil}"` is empty text, where jq prints `null`. Write
  `#{x || "null"}` to see it; this also replaces `false`.
- `jq -e` is `expipe --check`: a result of `false` or `nil` gives exit status 3, where jq has 1
  or 4 ([checks in scripts and CI](USAGE.md#checks-in-scripts-and-ci)). A `|>` line has no such
  option.

If `json()` stops with `invalid byte ...`, the next line usually says what the input looks
like. More about it is under
[Troubleshooting](TROUBLESHOOTING.md#troubleshooting).

## Getting started

### 1. Transform a string

Change text to upper case.

```sh example
printf 'hello world\n' |> String.upcase()
```

```text output
HELLO WORLD
```

The output of `printf` becomes the first argument of `String.upcase/1`. For
ASCII text alone, `tr a-z A-Z` does the same.

### 2. Turn a title into a file name

Trim a title, make it lower case and replace the spaces.

```sh example
printf '  Release Notes 2026 \n' |> String.trim() |> String.downcase() |> String.replace(" ", "-")
```

```text output
release-notes-2026
```

Each stage receives the result of the stage before it. `String.trim/1` removes
white space at both ends, including the final newline.

### 3. Split input into lines

Get a list with one element per line.

```sh example
printf 'web\ndb\ncache\n' |> lines()
```

```elixir output
["web", "db", "cache"]
```

`lines()` splits on line ends and ignores the final one. The result is a list, so
it is printed as an Elixir list. Most examples below begin with this step.

### 4. Filter lines

Keep the hosts whose name begins with `web`.

`hosts.txt`:

```text input hosts.txt
web-2
db-1
web-1
cache-1
web-2
db-1
web-3
```

```sh example
cat hosts.txt |> lines() |> Enum.filter(&String.starts_with?(&1, "web")) |> Enum.join("\n")
```

```text output
web-2
web-1
web-2
web-3
```

`Enum.filter/2` keeps the elements for which the function returns `true`;
`Enum.reject/2` is the opposite. `Enum.join("\n")` makes text with one line per
element again. For this filter alone, `grep '^web' hosts.txt` is simpler.

### 5. Change every line

Build a full host name from each short one.

```sh example
cat hosts.txt |> lines() |> Enum.map(&(&1 <> ".example.com")) |> Enum.uniq() |> Enum.join("\n")
```

```text output
web-2.example.com
db-1.example.com
web-1.example.com
cache-1.example.com
web-3.example.com
```

`Enum.map/2` calls the function for every element. `Enum.uniq/1` removes
duplicates and keeps the first of each, in the original order. `sort -u` removes
duplicates too, but sorts.

### 6. Sort numbers

Sort numbers from large to small.

```sh example
printf '10\n9\n100\n' |> lines() |> Enum.map(&String.to_integer/1) |> Enum.sort(:desc)
```

```elixir output
[100, 10, 9]
```

Lines are strings, and strings sort character by character: `"9"` comes after
`"100"`. `String.to_integer/1` makes numbers of them. The Unix way is `sort -rn`.

### 7. Count how often each line occurs

List each host with its number of occurrences, the most frequent first.

```sh example
cat hosts.txt |> lines() |> Enum.frequencies() |> Enum.sort_by(fn {host, n} -> {-n, host} end)
```

```elixir output
[{"db-1", 2}, {"web-2", 2}, {"cache-1", 1}, {"web-1", 1}, {"web-3", 1}]
```

`Enum.frequencies/1` returns a map from each value to its count. `Enum.sort_by/2`
sorts by what the function returns: here first by `-n`, so that large counts come
first, then by name. Without the name, the order of equal counts would be left to
the map. This pattern returns in many examples. `sort hosts.txt | uniq -c | sort
-rn` is the traditional form.

### 8. Find the most frequent words

Count words in a text, ignoring case and punctuation.

`notes.txt`:

```text input notes.txt
The deploy failed because the queue was full.
Restart the worker, then check the queue again.
If the queue is empty, close the ticket.
```

```sh example
cat notes.txt |> String.downcase() |> String.split(~r/[^a-z]+/, trim: true) |> Enum.frequencies() |> Enum.sort_by(fn {word, n} -> {-n, word} end) |> Enum.take(3)
```

```elixir output
[{"the", 6}, {"queue", 3}, {"again", 1}]
```

`~r/.../` is a regular expression. `String.split/3` splits wherever it matches,
here at everything that is not a letter from a to z; `trim: true` drops empty
pieces.

## Developer workflows

The Git examples run in any repository. The outputs shown come from a small
repository with invented authors that the test creates.

### 9. Commits per author

Count the commits of each author.

```sh example
git log --format=%an |> lines() |> Enum.frequencies() |> Enum.sort_by(fn {name, n} -> {-n, name} end) |> Enum.map_join("\n", fn {name, n} -> "#{n} #{name}" end)
```

```text output
3 Ada Example
2 Ben Example
1 Cleo Example
```

`Enum.map_join/3` changes each element to text and joins the results.
`git shortlog -sn HEAD` gives the same counts; the longer form is useful when you
want to go on from there.

### 10. Commits per month

See how the number of commits changed over time.

```sh example
git log --date=format:%Y-%m --format=%ad |> lines() |> Enum.frequencies() |> Enum.sort() |> Enum.map_join("\n", fn {month, n} -> "#{month} #{String.duplicate("#", n)}" end)
```

```text output
2026-09 ##
2026-10 ###
2026-11 #
```

Git formats the date, so Elixir only counts. Sorting a map gives a list of tuples
in the order of the keys. `String.duplicate/2` draws the bar.

### 11. Files that change most often

Find the files that the most commits touched.

```sh example
git log --format= --name-only |> lines() |> Enum.reject(&(&1 == "")) |> Enum.frequencies() |> Enum.sort_by(fn {file, n} -> {-n, file} end) |> Enum.take(3)
```

```elixir output
[{"src/cart.c", 3}, {"src/order.c", 2}, {"Makefile", 1}]
```

The empty format hides everything about a commit except its file names.
`Enum.reject/2` drops blank lines, which would be counted like a file name.
`Enum.frequencies_by(&Path.dirname/1)` in place of `Enum.frequencies()` counts per
directory instead.

### 12. Lines added per author

Add up a number that belongs to the last heading seen.

```sh example
git log --numstat --format='author %an' |> lines() |> Enum.reduce({nil, %{}}, fn "author " <> name, {_, sums} -> {name, sums}; "", acc -> acc; line, {name, sums} -> n = String.to_integer(hd(String.split(line))); {name, Map.update(sums, name, n, &(&1 + n))} end) |> elem(1) |> Enum.sort()
```

```elixir output
[{"Ada Example", 8}, {"Ben Example", 4}, {"Cleo Example", 4}]
```

`Enum.reduce/3` carries a value from line to line, as variables do in an awk
script. Here it is a tuple: the current author and the sums so far. The function
has three patterns: a line that begins with `author `, an empty line, and any
other line, which begins with the number of added lines. `Map.update/4` stores
the first number or adds to the existing one. Git prints `-` instead of a number
for binary files; this example would stop there with an error. The awk version is
shorter: `awk '/^author /{a=substr($0,8);next} NF{s[a]+=$1} END{for(a in s) print a, s[a]}'`.

### 13. Files by type

Count the files of a repository by extension.

```sh example
git ls-files |> lines() |> Enum.frequencies_by(&Path.extname/1) |> Enum.sort_by(fn {ext, n} -> {-n, ext} end)
```

```elixir output
[{".c", 2}, {".md", 2}, {"", 1}]
```

`Enum.frequencies_by/2` counts what the function returns for each element.
`Path.extname/1` returns the extension, or `""` for a file without one.

### 14. Compiler warnings by kind

Count warnings by the option that caused them.

Part of the compiler output:

```text input build.txt
cart.c:14:9: warning: unused variable 'total' [-Wunused-variable]
cart.c:52:17: warning: comparison of integer expressions of different signedness: 'int' and 'size_t' [-Wsign-compare]
```

```sh example
make 2>&1 |> then(&Regex.scan(~r/\[-W([^\]]+)\]/, &1, capture: :all_but_first)) |> List.flatten() |> Enum.frequencies() |> Enum.sort_by(fn {kind, n} -> {-n, kind} end)
```

```elixir output
[
  {"unused-variable", 3},
  {"format=", 1},
  {"sign-compare", 1},
  {"unused-parameter", 1}
]
```

`2>&1` belongs to the shell and sends the warnings into the pipe. `[^\]]+` takes
everything up to the closing bracket, because some names contain more than letters
and hyphens, such as GCC's `-Wformat=`.
`Regex.scan/3` expects the text as its *second* argument, but the pipe fills the
first. `then/2` solves this: it gives the value to a function, and `&1` marks
where it goes. The scan returns a list of groups for every match;
`List.flatten/1` removes the inner lists.

### 15. Warnings per file

Group the messages by file and keep the line numbers.

```sh example
make 2>&1 |> lines() |> Enum.filter(&(&1 =~ ~r/:\d+: warning:/)) |> Enum.map(&String.split(&1, ":")) |> Enum.group_by(&hd/1, fn [_, line | _] -> String.to_integer(line) end) |> Enum.sort()
```

```elixir output
[{"cart.c", [14, 52]}, {"order.c", [8, 31, 77, 90]}]
```

`Enum.group_by/3` takes two functions: the first returns the group, here the
first field, and the second returns what to keep. `[_, line | _]` matches a list,
names its second element and ignores the others. `=~` tests a text against a regular
expression. Requiring a number before `warning:` leaves out messages without a line
number, such as those of the linker.

### 16. Slowest tests

List the tests that took longest, with their result.

Part of the test output:

```text input go-test.txt
=== RUN   TestCheckout
    checkout_test.go:41: total is 1200, want 1250
--- FAIL: TestCheckout (0.31s)
```

```sh example
go test -v ./... |> then(&Regex.scan(~r/--- (\w+): (\w+) \(([\d.]+)s\)/, &1, capture: :all_but_first)) |> Enum.map(fn [result, name, time] -> {String.to_float(time), name, result} end) |> Enum.sort(:desc) |> Enum.take(3)
```

```elixir output
[
  {2.4, "TestImport", "PASS"},
  {0.75, "TestRefund", "PASS"},
  {0.31, "TestCheckout", "FAIL"}
]
```

Each match has three captured parts, which the function names and rearranges.
Tuples sort by their first element, so the time comes first.

### 17. Sum and average of a CSV column

Add up prices that are written with and without a decimal point.

`prices.csv`:

```text input prices.csv
item,price
desk lamp,20
notebook,3.50
stapler,12
pencil,0.75
tape,4.25
```

```sh example
cat prices.csv |> lines() |> Enum.drop(1) |> Enum.map(fn line -> {price, ""} = Float.parse(List.last(String.split(line, ","))); price end) |> then(&[sum: Enum.sum(&1), average: Enum.sum(&1) / length(&1)])
```

```elixir output
[sum: 40.5, average: 8.1]
```

`Enum.drop(1)` skips the header. `String.to_float/1` is the wrong tool here,
because it requires a decimal point and stops at `20`; `String.to_integer/1` stops
at `3.50`. `Float.parse/1` reads both and returns the number and the text after
it. The pattern `{price, ""}` accepts only a field with nothing after the number,
so `12 pcs` or an empty field stops with an error instead of giving a wrong sum.
Elixir has no function for the average, but `then/2` lets you use the list of
prices more than once.

The line is split at every comma. That is wrong for a file with quoted fields: in
`"lamp, black",20` the comma inside the quotes counts too. Here only the last field is
used, so such a line still gives the right price, but a price like `"1,250"` stops with an
error. See
[when to use something else](#when-to-use-something-else).

### 18. Aggregate a CSV file by group

Add up a column for each service.

`usage.csv`:

```text input usage.csv
service,region,cpu_hours
search,north,12.5
checkout,north,3.0
search,south,7.25
billing,south,1.5
checkout,south,4.5
search,north,2.25
```

```sh example
cat usage.csv |> lines() |> Enum.drop(1) |> Enum.map(&String.split(&1, ",")) |> Enum.group_by(&hd/1, &String.to_float(List.last(&1))) |> Enum.map(fn {service, hours} -> {service, Enum.sum(hours), Enum.max(hours)} end) |> Enum.sort()
```

```elixir output
[{"billing", 1.5, 1.5}, {"checkout", 7.5, 4.5}, {"search", 22.0, 12.5}]
```

After the grouping, every service has a list of numbers, so a second statistic
such as the maximum costs one more function call. `String.to_float/1` is enough
here, because every value has a decimal point; otherwise use `Float.parse/1` as in
example 17. A blank line stops with an error; drop blank lines first, as in
example 11.
Splitting at commas is right only for files without quoted fields. A line such as
`"search, internal",north,1.5` would be counted under a wrong name, without an error.
Standard Elixir has no CSV parser. For one sum, awk is shorter:
`awk -F, 'NR > 1 {s[$1] += $3} END {for (k in s) print k, s[k]}'`.

### 19. Compare a list with a file

Find the expected hosts that are missing.

`expected-hosts.txt`:

```text input expected-hosts.txt
cache-1
cache-2
db-1
db-2
web-1
web-2
web-3
```

```sh example
cat hosts.txt |> lines() |> then(&(lines(File.read!("expected-hosts.txt")) -- &1))
```

```elixir output
["cache-2", "db-2"]
```

`File.read!/1` reads a second file, relative to the current directory. `a -- b`
removes from list `a` the elements of list `b`. With sorted files, `comm` does
this too.

## Platform engineering and operations

The web server log in these examples has the request time in seconds as its last
field. The first lines of `access.log`:

```text input access.log
192.0.2.10 - - [01/Dec/2026:10:00:01 +0000] "GET /api/items HTTP/1.1" 200 512 0.035
192.0.2.11 - - [01/Dec/2026:10:00:02 +0000] "GET /api/items HTTP/1.1" 200 498 0.041
198.51.100.7 - - [01/Dec/2026:10:00:04 +0000] "POST /api/orders HTTP/1.1" 201 87 0.120
```

When such a line is split at white space, and counting from 0 as Elixir does, field
0 is the client, 6 the path, 8 the status and 9 the size. A public server also logs
broken requests without a method and a path, such as `"" 400 0`, and their fields are
in other positions. `grep ' HTTP/' access.log` in place of `cat access.log` leaves
them out.

### 20. Count HTTP status codes

See how many responses had each status.

```sh example
cat access.log |> lines() |> Enum.frequencies_by(&Enum.at(String.split(&1), 8)) |> Enum.sort()
```

```elixir output
[{"200", 5}, {"201", 2}, {"404", 2}, {"500", 1}, {"502", 2}]
```

`Enum.at/2` picks one element of a list, or gives `nil` if there is none. A blank
line in a log is therefore counted as `nil`; drop blank lines first, as in
example 11. The traditional form is just as good:
`awk '{print $9}' access.log | sort | uniq -c`.

### 21. Error rate per path

Show which paths return server errors, and how large their share is.

```sh example
cat access.log |> lines() |> Enum.map(&String.split/1) |> Enum.group_by(&Enum.at(&1, 6), &Enum.at(&1, 8)) |> Enum.map(fn {path, codes} -> {Enum.count(codes, &String.starts_with?(&1, "5")), length(codes), path} end) |> Enum.filter(fn {bad, _, _} -> bad > 0 end) |> Enum.sort_by(fn {bad, all, path} -> {-bad / all, path} end) |> Enum.map_join("\n", fn {bad, all, path} -> "#{path} #{bad} of #{all} (#{round(100 * bad / all)}%)" end)
```

```text output
/api/orders 2 of 4 (50%)
/api/items 1 of 5 (20%)
```

The grouping gives each path a list of its status codes. The next stage counts
the ones that begin with `5` and all of them. `/` always gives a floating-point
number; `round/1` makes an integer of it.

### 22. Median and slowest response time

Get two figures from the last column.

```sh example
cat access.log |> lines() |> Enum.map(&String.to_float(List.last(String.split(&1)))) |> Enum.sort() |> then(&[median: Enum.at(&1, div(length(&1), 2)), slowest: List.last(&1)])
```

```elixir output
[median: 0.044, slowest: 5.003]
```

`then/2` is useful here because the sorted list is needed three times. The result
is a *keyword list*, a list of named values. For an even number of values this
takes the upper one of the two in the middle. `String.to_float/1` needs a decimal
point; it rejects `"5"`.

### 23. Traffic per client

Add up requests and bytes for each address in one pass.

```sh example
cat access.log |> lines() |> Enum.map(&String.split/1) |> Enum.reduce(%{}, fn fields, acc -> size = String.to_integer(Enum.at(fields, 9)); Map.update(acc, hd(fields), {1, size}, fn {n, sum} -> {n + 1, sum + size} end) end) |> Enum.sort_by(fn {_, {_, bytes}} -> -bytes end)
```

```elixir output
[
  {"192.0.2.11", {2, 1003}},
  {"192.0.2.12", {2, 621}},
  {"192.0.2.10", {3, 612}},
  {"198.51.100.7", {3, 419}},
  {"203.0.113.5", {2, 306}}
]
```

The reduce starts with an empty map and stores a tuple of two sums under each
address. The pattern `{_, {_, bytes}}` reaches into the nested tuple; `_` ignores
a value. Apache can write `-` instead of the size when no body was sent;
`String.to_integer/1` stops there with an error.

### 24. Most frequent errors

Count error messages that differ only in their numbers.

`app.log`, which is longer than the file of the same name in the README
([this one](../test/fixtures/cookbook/app.log)):

```text input app.log
2026-12-01T10:00:01Z INFO web started
2026-12-01T10:00:02Z ERROR db timeout after 5000 ms
2026-12-01T10:00:03Z WARN web slow request 1200 ms
2026-12-01T10:00:31Z ERROR web upstream returned 502
2026-12-01T10:01:04Z ERROR db timeout after 5003 ms
2026-12-01T10:01:10Z ERROR web upstream returned 502
2026-12-01T10:01:12Z ERROR worker job 8841 failed
2026-12-01T10:03:40Z INFO worker job 8842 done
2026-12-01T10:03:41Z ERROR db timeout after 5001 ms
2026-12-01T10:03:59Z INFO web stopped
```

```sh example
grep -F ' ERROR ' app.log |> lines() |> Enum.map(&(&1 |> String.split(" ", parts: 3) |> List.last() |> String.replace(~r/\d+/, "N"))) |> Enum.frequencies() |> Enum.sort_by(fn {text, n} -> {-n, text} end) |> Enum.map_join("\n", fn {text, n} -> "#{n} #{text}" end)
```

```text output
3 db timeout after N ms
2 web upstream returned N
1 worker job N failed
```

`grep` filters before Elixir sees the data; use the tool that fits each step.
`parts: 3` stops splitting after two pieces, so the message stays whole. Replacing
every number with `N` makes equal kinds of messages equal.

### 25. Errors per minute

See when the errors happened.

```sh example
grep -F ' ERROR ' app.log |> lines() |> Enum.frequencies_by(&String.slice(&1, 11, 5)) |> Enum.sort()
```

```elixir output
[{"10:00", 2}, {"10:01", 3}, {"10:03", 1}]
```

`String.slice/3` takes 5 characters from position 11, which is the hour and the
minute. Minutes without an error do not appear.

### 26. JSON logs, one object per line

Compute the mean duration per service from a structured log.

`events.ndjson`:

```json input events.ndjson
{"level":"info","service":"web","ms":35}
{"level":"error","service":"db","ms":5000}
{"level":"info","service":"web","msg":"config reloaded"}
{"level":"info","service":"web","ms":41}
{"level":"error","service":"web","ms":310}
{"level":"info","service":"db","ms":4}
```

```sh example
cat events.ndjson |> lines() |> Enum.map(&json/1) |> Enum.filter(& &1["ms"]) |> Enum.group_by(& &1["service"], & &1["ms"]) |> Enum.map(fn {service, ms} -> {service, round(Enum.sum(ms) / length(ms))} end) |> Enum.sort()
```

```elixir output
[{"db", 2502}, {"web", 129}]
```

`json()` decodes one document, and here every line is a document of its own. So
split first, then decode each line with `&json/1`. Not every event has a duration:
`Enum.filter(& &1["ms"])` keeps those that do, because a missing key gives `nil`,
which counts as false. Without `lines()`, `json()` fails at the end of the first line, and a
hint names this form.

### 27. Kubernetes: containers that wait

List containers that do not start, with the reason and the number of restarts.

One item of the `kubectl` output, reduced to the fields that the examples use:

```json input pods.json
  {"metadata": {"namespace": "shop", "name": "worker-5f6b-fghij"},
   "spec": {"nodeName": "node-b", "containers": [
     {"name": "worker", "resources": {"requests": {"cpu": "1", "memory": "1Gi"}}}]},
   "status": {"phase": "Running", "containerStatuses": [
     {"name": "worker", "restartCount": 14, "state": {"waiting": {"reason": "CrashLoopBackOff"}}}]}},
```

```sh example
kubectl get pods -A -o json |> json() |> then(&for pod <- &1["items"], c <- pod["status"]["containerStatuses"] || [], reason = c["state"]["waiting"]["reason"], do: "#{pod["metadata"]["namespace"]}/#{pod["metadata"]["name"]} #{c["name"]}: #{reason}, #{c["restartCount"]} restarts") |> Enum.join("\n")
```

```text output
shop/worker-5f6b-fghij worker: CrashLoopBackOff, 14 restarts
```

`for` is a list comprehension, as in Python: for every pod, for every container
status, build a text. A pending pod may have no container statuses, so `|| []`
supplies an empty list. The part `reason = ...` also works as a filter: when it is
`nil`, the container is skipped. Reading a key of `nil` gives `nil` again, so the
path can be followed without checks.

### 28. Kubernetes: pods per phase and node

Count pods by two properties at once.

```sh example
kubectl get pods -A -o json |> json() |> Map.fetch!("items") |> Enum.frequencies_by(&{&1["status"]["phase"], &1["spec"]["nodeName"]}) |> Enum.sort()
```

```elixir output
[{{"Pending", nil}, 1}, {{"Running", "node-a"}, 1}, {{"Running", "node-b"}, 2}]
```

A tuple can be a key, so no text has to be glued together. The pending pod has no
node yet, which shows as `nil`. `Map.fetch!/2` stops with an error if the key is
missing, where `["items"]` would silently give `nil`.

### 29. Kubernetes: requested CPU per namespace

Add up quantities that are written in two units.

```sh example
kubectl get pods -A -o json |> json() |> Map.fetch!("items") |> Enum.flat_map(fn pod -> Enum.map(pod["spec"]["containers"], &{pod["metadata"]["namespace"], &1["resources"]["requests"]["cpu"] || "0"}) end) |> Enum.group_by(&elem(&1, 0), fn {_, cpu} -> case Integer.parse(cpu) do {n, "m"} -> n; {n, ""} -> n * 1000 end end) |> Enum.map(fn {namespace, cpus} -> "#{namespace}: #{Enum.sum(cpus)}m" end) |> Enum.sort() |> Enum.join("\n")
```

```text output
metrics: 500m
shop: 1300m
```

`Enum.flat_map/2` turns each pod into a list of containers and joins the lists.
`Integer.parse/1` returns the number and the text after it: `"250m"` gives
`{250, "m"}` and `"1"` gives `{1, ""}`. `case` chooses by pattern. Another
notation, such as `"0.5"`, matches neither and stops with an error instead of
giving a wrong sum.

### 30. Cloud CLI: a short inventory as JSON

Reduce a deeply nested listing to the fields that another program needs.

One group of the listing, reduced in the same way:

```json input instances.json
  {"Instances": [
    {"InstanceId": "i-example-0003", "InstanceType": "m6i.large", "State": {"Name": "running"},
     "Tags": [{"Key": "Name", "Value": "db-1"}]},
    {"InstanceId": "i-example-0004", "InstanceType": "t3.nano", "State": {"Name": "running"}},
    {"InstanceId": "i-example-0005", "InstanceType": "t3.micro", "State": {"Name": "running"}, "Tags": []}]}
```

```sh example
aws ec2 describe-instances --output json |> json() |> Map.fetch!("Reservations") |> Enum.flat_map(& &1["Instances"]) |> Enum.filter(&(&1["State"]["Name"] == "running")) |> Enum.map(fn i -> tags = Map.new(i["Tags"] || [], &{&1["Key"], &1["Value"]}); %{"name" => tags["Name"], "team" => tags["team"], "type" => i["InstanceType"]} end) |> to_json()
```

```json output
[{"name":"web-1","team":"shop","type":"t3.small"},{"name":"db-1","team":null,"type":"m6i.large"},{"name":null,"team":null,"type":"t3.nano"},{"name":null,"team":null,"type":"t3.micro"}]
```

`Map.new/2` turns the list of `Key` and `Value` pairs into a map, so that a tag can
be read by its name. An instance that was never tagged has no `Tags` field, so
`|| []` supplies an empty list; its name and team are then `nil`. A function can
contain several expressions, separated by `;`, and returns the last one.
`to_json()` writes real JSON; `nil` becomes `null`.

### 31. API response: a table for people

Print one line per order, with aligned columns.

Part of the response:

```json input orders.json
  {"id": 101, "status": "paid", "customer": {"name": "Example Bakery"}, "lines": [
    {"sku": "A-1", "qty": 2, "cents": 450}, {"sku": "B-7", "qty": 1, "cents": 1999}]},
```

```sh example
curl -s https://api.example.com/orders |> json() |> Map.fetch!("orders") |> Enum.map_join("\n", &"#{&1["id"]}  #{String.pad_trailing(&1["customer"]["name"], 16)}#{&1["status"]}")
```

```text output
101  Example Bakery  paid
102  Sample Cafe     open
103  Example Bakery  paid
```

`&"..."` is a function that returns a string with the inserted values.
`String.pad_trailing/2` fills the name with spaces up to 16 characters. It does not
accept `nil`: if your API can leave out the name, write
`&1["customer"]["name"] || "-"`.

### 32. API response: totals from nested lists

Compute the amount that each customer has paid.

```sh example
curl -s https://api.example.com/orders |> json() |> Map.fetch!("orders") |> Enum.filter(&(&1["status"] == "paid")) |> Enum.group_by(& &1["customer"]["name"], fn order -> Enum.sum(for l <- order["lines"], do: l["qty"] * l["cents"]) end) |> Map.new(fn {name, totals} -> {name, Enum.sum(totals)} end) |> to_json()
```

```json output
{"Example Bakery":3649}
```

There are lists inside a list: the inner `for` adds up the lines of one order, and
the last stage adds up the orders of one customer. The amounts are integers in
cents, so nothing is rounded. `Map.new/2` keeps the result a map, which becomes a
JSON object.

### 33. Memory per user

Add up the resident memory of all processes of each user.

Part of the process list:

```text input ps.txt
USER       PID    RSS COMMAND
root         1  11840 init
www        812  48200 nginx
```

```sh example
ps -eo user,pid,rss,comm |> lines() |> Enum.drop(1) |> Enum.map(&String.split/1) |> Enum.group_by(&hd/1, fn [_, _, rss | _] -> String.to_integer(rss) end) |> Enum.map(fn {user, rss} -> {Enum.sum(rss), user, length(rss)} end) |> Enum.sort(:desc) |> Enum.map_join("\n", fn {kb, user, n} -> "#{String.pad_leading("#{div(kb, 1024)}", 5)} MB  #{user} (#{n})" end)
```

```text output
  387 MB  app (2)
  200 MB  postgres (2)
   97 MB  www (2)
   11 MB  root (1)
```

`ps` reports the size in units of 1024 bytes. `div/2` divides integers and drops
the remainder. Shared memory is counted once for each process, so the sum is an
upper bound.

## More advanced Elixir

### 34. Change one field of a JSON document

Set the number of replicas and print the document again.

```sh example
kubectl get deployment web -o json |> json() |> put_in(["spec", "replicas"], 5) |> to_json()
```

```json output
{"kind":"Deployment","metadata":{"name":"web"},"spec":{"paused":false,"replicas":5}}
```

`put_in/3` returns a copy of the nested map with one value replaced;
`update_in/3` takes a function instead of a value, and `get_in/2` reads. The keys
come out in a different order than they went in, which has no meaning in JSON.
If the order matters to you, use `jq '.spec.replicas = 5'`, which keeps it.

### 35. Group by two levels

Build a nested map: hours by region, then by service.

```sh example
cat usage.csv |> lines() |> Enum.drop(1) |> Enum.map(&String.split(&1, ",")) |> Enum.group_by(&Enum.at(&1, 1)) |> Map.new(fn {region, rows} -> {region, Enum.reduce(rows, %{}, fn [service, _, hours], acc -> h = String.to_float(hours); Map.update(acc, service, h, &(&1 + h)) end)} end) |> to_json()
```

```json output
{"north":{"checkout":3.0,"search":14.75},"south":{"billing":1.5,"checkout":4.5,"search":7.25}}
```

The outer step groups the rows by region. For each region, a reduce adds up the
hours per service in a second map. With `get_in(["north", "search"])` in place of
`to_json()` you would read one number.

### 36. Find the longest silence in a log

Calculate with real times, not with text.

```sh example
cat app.log |> lines() |> Enum.map(fn line -> {:ok, time, _} = DateTime.from_iso8601(hd(String.split(line))); {time, line} end) |> Enum.chunk_every(2, 1, :discard) |> Enum.map(fn [{a, _}, {b, line}] -> {DateTime.diff(b, a), line} end) |> Enum.max() |> then(fn {seconds, line} -> "#{seconds} s before: #{line}" end)
```

```text output
148 s before: 2026-12-01T10:03:40Z INFO worker job 8842 done
```

`DateTime.from_iso8601/1` returns `{:ok, time, offset}` or an error; the pattern
on the left of `=` takes the time and stops the program if there was an error.
`Enum.chunk_every(2, 1, :discard)` makes overlapping pairs of neighbors.
`DateTime.diff/2` gives the difference in seconds.

### 37. Classify with patterns

Sort log lines into classes with one function clause per case.

```sh example
cat app.log |> lines() |> Enum.map(&String.split/1) |> Enum.map(fn [_, "ERROR", "db" | _] -> "database"; [_, "ERROR", service | _] when service in ["web", "worker"] -> "application"; [_, level | _] -> String.downcase(level) end) |> Enum.frequencies() |> Enum.sort()
```

```elixir output
[{"application", 3}, {"database", 3}, {"info", 3}, {"warn", 1}]
```

The clauses are tried from left to right. The first accepts only errors of `db`,
the second has an additional condition after `when`, and the last one accepts
every other line of at least two words. A shorter line, such as a blank one, fits no
clause and stops with an error. This replaces a chain of `if` and `else`.

## Things that surprise newcomers

### 38. The input is one string

Without `lines()`, functions see all the text at once.

```sh example
printf 'web\ndb\n' |> String.length()
```

```elixir output
7
```

These are the characters of both lines and of both line ends. Functions of `Enum`
do not accept a string at all; call `lines()` or `String.split/1` first.

### 39. A final newline is not part of a number

Conversions are strict.

```sh example
printf '42\n' |> String.to_integer()
```

```text output exit=1
expipe: ** (ArgumentError) errors were found at the given arguments: * 1st argument: not a textual representation of an integer
```

This is what a runtime error looks like: one message on standard error that begins
with `expipe:`, no result, exit status 1. Add `String.trim()` before the
conversion, or use `lines()`, which removes line ends.

### 40. Numbers with a unit

Read the number at the beginning of a text.

```sh example
printf '35ms\n5s\nn/a\n' |> lines() |> Enum.map(&Integer.parse/1)
```

```elixir output
[{35, "ms"}, {5, "s"}, :error]
```

`Integer.parse/1` does not stop at other text. It returns the number and the rest,
or `:error`. Names with a leading colon are *atoms*, constants that stand for
themselves.

### 41. A mistake in the expression

A missing parenthesis is found before the expression runs.

```sh example
printf 'web\ndb\n' |> lines() |> Enum.map(&String.upcase/1
```

```text output exit=2
expipe: 1:20: syntax error: missing terminator: )
```

The message gives line and column, counted from the start of the Elixir part. The
exit status is 2. The shell command was started all the same, but the expression
has not run. Press Up to get the line back and correct it.

### 42. Save the result, or go on with a shell command

Write a sorted list of the hosts to a file.

```sh example
cat hosts.txt | expipe 'lines() |> Enum.uniq() |> Enum.join("\n")' | sort > unique-hosts.txt; cat unique-hosts.txt
```

```text output
cache-1
db-1
web-1
web-2
web-3
```

Everything after the first unquoted `|>` is Elixir, up to the end of the line. So
`cat hosts.txt |> lines() > out.txt` writes no file, and `| sort` or `| grep web`
after the Elixir part does not start a command. Use the command form instead:
`COMMAND | expipe 'ELIXIR' > FILE`, or `COMMAND | expipe 'ELIXIR' | sort`. The
quotes end the Elixir part, and the shell reads the rest. This needs `expipe` on
your `PATH`. If the expression itself contains a single quote, write it as `'\''`.

### More of them

- **Text or value.** A string is printed as text, without quotes. A list of strings
  is printed as a list. Add `Enum.join("\n")` when you want lines.
- **Maps have no order.** Small maps with string keys usually print sorted by key.
  That is not a promise, and larger maps do not. Use `Enum.sort/1` or
  `Enum.sort_by/2`, which give a list, when the order matters.
- **Elixir's notation is not JSON.** `%{"a" => nil}` is for people. Use
  `to_json()` when a program reads the output. JSON has no tuples, so `to_json()`
  fails for a list such as `[{"web", 2}]`; make a map with `Map.new/1` or lists
  with `Enum.map(&Tuple.to_list/1)`.
- **Short functions cannot be nested.** `&(... &(...) ...)` is an error. Write the
  outer one with `fn`.
- **`IO.puts` prints twice.** It prints the text and returns `:ok`, which is then
  printed as the result. Return the text instead.

## When to use something else

expipe fits when

- the data is structured or nested, such as JSON from an API or from `kubectl`;
- the task has several steps: group, add up, sort, format;
- the values have types: numbers with units, times, lists;
- you would otherwise combine `jq`, `awk` and `sort` in one line, or start a small
  Python script.

The traditional tools stay the simpler choice for

- one step: `grep` to filter, `cut` or `awk '{print $2}'` for one column,
  `sort | uniq -c` to count, `jq '.items[].name'` for one field;
- very large or endless input: expipe reads everything into memory before it
  evaluates, so `tail -f app.log |> ...` never prints anything. `grep`, `awk` and
  `sed` work line by line, and awk was 7 to 17 times faster on a log of 10 or 30 MB
  ([figures](USAGE.md#larger-input));
- CSV with quoted fields, that is, with commas, quotes or line breaks inside a value: use a
  program with a CSV parser, such as Python with its `csv` module;
- scripts that have to run on machines without Elixir;
- small text changes, where `tr` or `sed` is less to type.

Both combine well. Filter with `grep` first and let Elixir work on the rest, as in
example 24.

**Cost.** The first call in a shell takes about a quarter of a second, because it
starts an Elixir VM. Later calls take about as long as any short pipeline
([measurements](ACCEPTANCE.md#benchmark)). The VM uses memory while it is there; it
ends with the shell or after ten minutes without a call. In a script every call
starts its own VM, so do not call expipe in a loop over many files.

## The data, and how the examples are tested

All data is invented. The input files are in
[`test/fixtures/cookbook/`](../test/fixtures/cookbook). To try the examples that
begin with `cat` or `grep`, change to that directory. The other examples show the
command that you would really use. When they are tested, these files stand in for
the output of the commands:

| Command | File |
| --- | --- |
| `kubectl get pods -A -o json` | [pods.json](../test/fixtures/cookbook/pods.json) |
| `kubectl get deployment web -o json` | [deployment.json](../test/fixtures/cookbook/deployment.json) |
| `aws ec2 describe-instances --output json` | [instances.json](../test/fixtures/cookbook/instances.json) |
| `curl -s https://api.example.com/orders` | [orders.json](../test/fixtures/cookbook/orders.json) |
| `ps -eo user,pid,rss,comm` | [ps.txt](../test/fixtures/cookbook/ps.txt) |
| `make` | [build.txt](../test/fixtures/cookbook/build.txt) |
| `go test -v ./...` | [go-test.txt](../test/fixtures/cookbook/go-test.txt) |

To try one of these, replace the command by `cat` and the file.

`make test` reads this page, types every example into a real interactive Zsh and
compares what appears with the output shown here
([cookbook.test.zsh](../test/zsh/cookbook.test.zsh)). The test finds the blocks by
the words after the language name, which GitHub does not show:

- `sh example`: one line, typed as it is;
- `text output`, or another language: the exact output of the example before it.
  `exit=1` states an exit status other than 0;
- `text input FILE`: an excerpt, which must occur in that file.

The equivalents for other tools in the text and in the table are not part of this
test.
