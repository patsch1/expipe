defmodule Expipe.DocLinksTest do
  # Every link in a Markdown file of the repository that points into the repository:
  # the file is there, and so is the heading that an #anchor names. Links to other sites
  # are not fetched, because tests do not use the network.
  use ExUnit.Case, async: true

  @root Path.expand("../..", __DIR__)
  @version Mix.Project.config()[:version]
  # The release notes link to the files of their tag, because they are also read
  # outside the repository. For the current version these are the files here.
  @tag_url "https://github.com/patsch1/expipe/blob/v#{@version}/"
  @tap "packaging/homebrew/tap/"

  @documents ["*.md", "docs/**/*.md", "packaging/**/*.md", ".github/**/*.md"]
             |> Enum.flat_map(&Path.wildcard(Path.join(@root, &1), match_dot: true))
             |> Enum.map(&Path.relative_to(&1, @root))

  test "the documents are found" do
    for path <- ["README.md", "docs/README.md", "docs/SPEC.md", "packaging/homebrew/README.md"],
        do: assert(path in @documents)
  end

  for path <- @documents do
    test "links in #{path}" do
      path = unquote(path)
      text = File.read!(Path.join(@root, path))
      broken = for {line, link} <- links(text), error = error(path, link), do: {line, link, error}

      assert broken == [],
             Enum.map_join(broken, "\n", fn {line, link, error} ->
               "#{path}:#{line}: #{link}: #{error}"
             end)
    end
  end

  test "links are found as GitHub shows them" do
    text = """
    [a](one.md) and ![b](two.png "title"), [`c`
    d](three.md#x), [![e](four.svg)](five.md), <img src="six.gif">, [f](<se ven.md>)
    `[no](code.md)` ``[no](`code`.md)``
    <!-- [no](comment.md) -->
    ```text
    [no](block.md)
    ```
       ````md
       ```
       [no](block.md)
       ````
    [g]: eight.md
    """

    assert links(text) == [
             {1, "one.md"},
             {1, "two.png"},
             {2, "three.md#x"},
             {2, "four.svg"},
             {2, "five.md"},
             {2, "six.gif"},
             {2, "se ven.md"},
             {12, "eight.md"}
           ]
  end

  test "anchors are those of GitHub" do
    text = """
    # A · Value, `code` & (more)
    ## Entries with a raw `|>`
    ## Same
    ## Same ##
    ## [Link](x.md) and snake_case, **bold**
    ## Größe: 1.5
    <a id="By-Hand"></a>
    ```sh
    # not a heading
    ```
    """

    assert anchors(text) == [
             "a--value-code--more",
             "entries-with-a-raw-",
             "same",
             "same-1",
             "link-and-snake_case-bold",
             "größe-15",
             "By-Hand"
           ]
  end

  test "broken links are reported" do
    assert error("docs/SPEC.md", "USAGE.md#cli") == nil
    assert error("docs/SPEC.md", "../test/fixtures/cookbook") == nil
    assert error("docs/SPEC.md", "https://example.com/missing") == nil
    assert error("docs/SPEC.md", @tag_url <> "docs/USAGE.md#cli") == nil

    assert error(@tap <> "README.md", "LICENSE") == nil
    assert error(@tap <> "README.md", "NOTICE")

    for link <- [
          "missing.md",
          "usage.md",
          "USAGE.md#missing",
          "#missing",
          "../../outside.md",
          "/docs/USAGE.md",
          @tag_url <> "docs/USAGE.md#missing"
        ],
        do: assert(error("docs/SPEC.md", link), link)
  end

  ## Links

  # {line, target} of each link, image and reference, and of `href` and `src` in HTML.
  defp links(text) do
    text = without_code(text)

    # The text of a link may contain an image or other brackets, so only its end counts.
    ~r/\]\(\s*(?:<([^>\n]*)>|([^\s()]*(?:\([^\s()]*\)[^\s()]*)*))(?:\s+["'(][^)]*)?\s*\)|^ {0,3}\[[^\]\n]+\]:\s*(\S+)|\s(?:href|src)="([^"]*)"/m
    |> Regex.scan(text, return: :index)
    |> Enum.map(fn [{start, _} | groups] ->
      {from, length} = Enum.find(groups, fn {from, length} -> from >= 0 and length > 0 end)
      {line(text, start), binary_part(text, from, length)}
    end)
  end

  defp line(text, offset),
    do: length(:binary.matches(binary_part(text, 0, offset), "\n")) + 1

  # Blocks, comments and `spans` of code become blank, but the lines keep their numbers.
  defp without_code(text) do
    text = text |> lines_without_blocks() |> Enum.join("\n")

    Regex.replace(~r/<!--.*?-->|(?<!`)(`+)(?!`).+?(?<!`)\1(?!`)/s, text, fn code ->
      String.replace(code, ~r/[^\n]/u, "")
    end)
  end

  defp lines_without_blocks(text) do
    {lines, _} =
      text
      |> String.split("\n")
      |> Enum.map_reduce(nil, fn line, fence ->
        case {Regex.run(~r/^\s*(?:> ?)*(`{3,}|~{3,})(.*)$/, line), fence} do
          {[_, new, _], nil} -> {"", new}
          {[_, new, rest], _} -> {"", if(closes?(new, rest, fence), do: nil, else: fence)}
          {nil, nil} -> {line, nil}
          {nil, _} -> {"", fence}
        end
      end)

    lines
  end

  defp closes?(new, rest, fence), do: String.starts_with?(new, fence) and String.trim(rest) == ""

  ## Targets

  # What is wrong with the link, or nil.
  defp error(document, @tag_url <> target), do: error(document, "", target)

  defp error(document, link) do
    cond do
      link =~ ~r/^[a-z][a-z0-9+.-]*:/i -> nil
      String.starts_with?(link, "/") -> "not relative"
      true -> error(document, Path.dirname(document), link)
    end
  end

  defp error(document, dir, target) do
    {file, anchor} =
      case String.split(target, "#", parts: 2) do
        ["", anchor] -> {document, anchor}
        [file, anchor] -> {join(dir, URI.decode(file)), anchor}
        [file] -> {join(dir, URI.decode(file)), nil}
      end

    cond do
      file == nil -> "outside the repository"
      not there?(file) and not in_tap?(file) -> "no such file"
      anchor == nil -> nil
      URI.decode(anchor) in anchors(File.read!(Path.join(@root, file))) -> nil
      true -> "no such heading"
    end
  end

  defp join(dir, file) do
    Enum.reduce_while(Path.split(Path.join(dir, file)), [], fn
      ".", acc -> {:cont, acc}
      "..", [] -> {:halt, nil}
      "..", [_ | acc] -> {:cont, acc}
      name, acc -> {:cont, [name | acc]}
    end)
    |> then(&(&1 && Enum.join(Enum.reverse(&1), "/")))
  end

  # The directory tap/ becomes the root of another repository. The script that writes it
  # copies more files there, such as the license.
  defp in_tap?(@tap <> name) do
    script = File.read!(Path.join(@root, "packaging/homebrew/make-tap.sh"))

    case Regex.run(~r{^cat "\$here/([^"]+)" > "\$dir/#{Regex.escape(name)}"$}m, script) do
      [_, source] -> "packaging/homebrew" |> join(source) |> there?()
      nil -> false
    end
  end

  defp in_tap?(_), do: false

  # File.exists?/1 would accept another case on macOS, where GitHub finds nothing.
  defp there?(file) do
    file
    |> Path.split()
    |> Enum.reduce_while(@root, fn name, dir ->
      case File.ls(dir) do
        {:ok, names} -> if name in names, do: {:cont, Path.join(dir, name)}, else: {:halt, nil}
        _ -> {:halt, nil}
      end
    end)
    |> is_binary()
  end

  # In lower case, without punctuation, with a hyphen for each space. A heading that
  # occurs again gets a number.
  defp anchors(text) do
    lines = lines_without_blocks(text)

    headings =
      for line <- lines,
          [_, heading] <- [Regex.run(~r/^ {0,3}\#{1,6}\s+(.*?)(?:\s+#+)?\s*$/, line)] do
        heading
        |> String.replace(~r/!?\[([^\]]*)\]\([^)]*\)/, "\\1")
        |> String.downcase()
        |> String.replace(~r/[^\p{L}\p{M}\p{N}\p{Pc} -]/u, "")
        |> String.replace(" ", "-")
      end

    by_hand = Regex.scan(~r/<a\s+(?:id|name)="([^"]+)"/, Enum.join(lines, "\n"))
    numbered(headings) ++ for([_, id] <- by_hand, do: id)
  end

  defp numbered(headings) do
    {anchors, _} =
      Enum.map_reduce(headings, %{}, fn heading, seen ->
        anchor =
          Stream.iterate(Map.get(seen, heading, 0), &(&1 + 1))
          |> Stream.map(&if(&1 == 0, do: heading, else: "#{heading}-#{&1}"))
          |> Enum.find(&(not is_map_key(seen, &1)))

        {anchor, seen |> Map.update(heading, 1, &(&1 + 1)) |> Map.put_new(anchor, 1)}
      end)

    anchors
  end
end
