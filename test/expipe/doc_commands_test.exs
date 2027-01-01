defmodule Expipe.DocCommandsTest do
  # Commands in the documents are copied to a prompt. An interactive Zsh has
  # INTERACTIVE_COMMENTS off by default: there `make build # offline` passes `#` and
  # `offline` to make. So the explanation of a command stands outside the block.
  use ExUnit.Case, async: true

  @root Path.expand("../..", __DIR__)
  @documents ["*.md", "docs/**/*.md", "packaging/**/*.md", ".github/**/*.md"]
             |> Enum.flat_map(&Path.wildcard(Path.join(@root, &1), match_dot: true))
             |> Enum.map(&Path.relative_to(&1, @root))

  test "no command to copy has a comment" do
    assert "README.md" in @documents

    found =
      for path <- @documents,
          {number, line} <- comments(File.read!(Path.join(@root, path))),
          do: "#{path}:#{number}: #{line}"

    assert found == [], Enum.join(found, "\n")
  end

  # The decoder counts bytes from 0 and `tail` from 1.
  test "U13 the documented look at the byte offset of an error starts at that byte" do
    text = File.read!(Path.join(@root, "docs/TROUBLESHOOTING.md"))
    assert [_, command] = Regex.run(~r/`COMMAND \\\| (tail -c [^`]*)`/, text)
    command = String.replace(command, "\\|", "|")

    for {input, seen} <- [{~s({"a":1}X rest), "X rest"}, {"INFO", "INFO"}] do
      error = assert_raise JSON.DecodeError, fn -> JSON.decode!(input) end
      script = "M=#{error.offset}; printf %s \"$1\" | " <> command
      assert System.cmd("/bin/sh", ["-c", script, "sh", input]) == {seen, 0}
    end
  end

  test "comments are found in blocks of commands only" do
    text = """
    # Heading
    ```sh
    make build   # offline
    printf x | expipe '"\#{input}"'
    ```
      ```sh example
      # Fast
      ```
    ```text
    a # b
    ```
    ```sh script
    x=1 # a script may have comments
    ```
    """

    assert comments(text) == [{3, "make build   # offline"}, {7, "# Fast"}]
  end

  # A `#` between spaces. Quotes are not parsed, so a quoted ` # ` counts, too.
  defp comments(text) do
    {found, _} =
      text
      |> String.split("\n")
      |> Enum.with_index(1)
      |> Enum.flat_map_reduce(nil, fn {line, number}, block ->
        case {Regex.run(~r/^\s*```\s*(.*?)\s*$/, line), block} do
          {[_, info], nil} -> {[], info}
          {[_, _], _} -> {[], nil}
          {nil, block} -> {comment(block, number, line), block}
        end
      end)

    found
  end

  defp comment(block, number, line) do
    if block in ["sh", "sh example", "sh recall"] and line =~ ~r/(^|\s)#(\s|$)/,
      do: [{number, String.trim(line)}],
      else: []
  end
end
