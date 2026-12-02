defmodule JidoFactory.Work do
  @moduledoc """
  Work stations for a designed factory. Each module is a `Jido.Action` that
  does real work on the text of a document and records its result in the
  item data. No station is a mock.
  """

  defmodule Normalize do
    use JidoFactory.Station,
      name: "normalize_text",
      id: "work/normalize",
      description: "Removes extra spaces and blank lines."

    @impl true
    def run(%{item: item}, _context) do
      before = item.data[:text] || ""

      text =
        before
        |> String.replace(~r/\r\n?/, "\n")
        |> String.replace(~r/[ \t]+/, " ")
        |> String.replace(~r/ ?\n ?/, "\n")
        |> String.replace(~r/\n{3,}/, "\n\n")
        |> String.trim()

      {:ok,
       %{
         item: put_data(item, %{text: text}),
         events: ["Normalize: #{String.length(before)} characters became #{String.length(text)}"]
       }}
    end
  end

  defmodule Validate do
    use JidoFactory.Station,
      name: "validate_text",
      id: "work/validate",
      description: "Stops the item if the text is empty or longer than 2,000 characters."

    @impl true
    def run(%{item: item}, _context) do
      text = String.trim(item.data[:text] || "")

      cond do
        text == "" ->
          {:ok,
           %{
             stop: %{
               auto: false,
               scope: "Item",
               reason: "The text is empty",
               owner: "Submitter",
               release: "the item has text, or a person discards it"
             }
           }}

        String.length(text) > 2000 ->
          {:ok,
           %{
             stop: %{
               auto: false,
               scope: "Item",
               reason: "The text has #{String.length(text)} characters. The limit is 2,000.",
               owner: "Submitter",
               release: "a person discards the item"
             }
           }}

        true ->
          {:ok,
           %{item: put_data(item, %{valid: true}), events: [good("Validate: the text is valid")]}}
      end
    end
  end

  defmodule WordCount do
    use JidoFactory.Station,
      name: "count_words",
      id: "work/word-count",
      description: "Counts the words, lines, and characters."

    @impl true
    def run(%{item: item}, _context) do
      text = item.data[:text] || ""

      counts = %{
        words: length(String.split(text, ~r/\s+/, trim: true)),
        lines: length(String.split(text, "\n", trim: true)),
        characters: String.length(text)
      }

      {:ok,
       %{
         item: put_data(item, counts),
         events: [
           "Word count: #{counts.words} words, #{counts.lines} lines, #{counts.characters} characters"
         ]
       }}
    end
  end

  defmodule Keywords do
    use JidoFactory.Station,
      name: "find_keywords",
      id: "work/keywords",
      description: "Finds the five most frequent words."

    @stop ~w(the a an and or of to in on for is are was were be it this that with as at by from not no we you they i our your its can will have has had do does but if so than then there into out up about)

    @impl true
    def run(%{item: item}, _context) do
      keywords =
        (item.data[:text] || "")
        |> String.downcase()
        |> String.split(~r/[^\p{L}\p{N}']+/u, trim: true)
        |> Enum.reject(&(&1 in @stop or String.length(&1) < 3))
        |> Enum.frequencies()
        |> Enum.sort_by(fn {word, count} -> {-count, word} end)
        |> Enum.take(5)
        |> Enum.map(&elem(&1, 0))

      {:ok,
       %{
         item: put_data(item, %{keywords: keywords}),
         events: ["Keywords: #{Enum.join(keywords, ", ")}"]
       }}
    end
  end

  defmodule RedactEmails do
    use JidoFactory.Station,
      name: "redact_emails",
      id: "work/redact-emails",
      description: "Replaces each email address with [redacted]."

    @email ~r/[\w.+-]+@[\w-]+(\.[\w-]+)+/

    @impl true
    def run(%{item: item}, _context) do
      text = item.data[:text] || ""
      count = length(Regex.scan(@email, text))

      {:ok,
       %{
         item:
           put_data(item, %{text: Regex.replace(@email, text, "[redacted]"), redacted: count}),
         events: [
           "Redact: #{count} email #{if count == 1, do: "address", else: "addresses"} removed"
         ]
       }}
    end
  end

  defmodule Summarize do
    use JidoFactory.Station,
      name: "first_sentence",
      id: "work/summary",
      description: "Takes the first sentence as the summary. This is a text rule, not a model."

    @impl true
    def run(%{item: item}, _context) do
      summary =
        (item.data[:text] || "")
        |> String.split(~r/(?<=[.!?])\s+/, parts: 2)
        |> hd()
        |> String.slice(0, 160)

      {:ok, %{item: put_data(item, %{summary: summary}), events: ["Summary: #{summary}"]}}
    end
  end

  defmodule Slug do
    use JidoFactory.Station,
      name: "make_slug",
      id: "work/slug",
      description: "Makes a URL slug from the title."

    @impl true
    def run(%{item: item}, _context) do
      slug =
        item.title
        |> String.downcase()
        |> String.replace(~r/[^a-z0-9]+/, "-")
        |> String.trim("-")
        |> String.slice(0, 60)

      {:ok, %{item: put_data(item, %{slug: slug}), events: ["Slug: #{slug}"]}}
    end
  end

  defmodule Checksum do
    use JidoFactory.Station,
      name: "sha256_checksum",
      id: "work/checksum",
      description: "Calculates the SHA-256 checksum of the text."

    @impl true
    def run(%{item: item}, _context) do
      sha = :crypto.hash(:sha256, item.data[:text] || "") |> Base.encode16(case: :lower)

      {:ok,
       %{
         item: put_data(item, %{sha256: sha, state: "Complete"}),
         events: [good("Checksum: sha256 #{String.slice(sha, 0, 16)}…")]
       }}
    end
  end

  defmodule Decision do
    use JidoFactory.Station,
      name: "record_decision",
      id: "work/decision",
      description: "Records the decision of a person at a gate."

    @impl true
    def run(%{item: item, decision: decision}, _context) do
      reviews = (item.data[:reviews] || []) ++ [decision]

      event =
        if decision == "reject",
          do: bad("Review: rejected. The item returns for rework."),
          else: good("Review: #{decision}")

      {:ok, %{item: put_data(item, %{reviews: reviews}), events: [event]}}
    end
  end
end
