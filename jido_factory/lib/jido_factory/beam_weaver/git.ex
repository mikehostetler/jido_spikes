defmodule JidoFactory.BeamWeaver.Git do
  @moduledoc "Runs `git` for the BeamWeaver stations. Hooks are off, and the identity is fixed."

  @identity [
    "-c",
    "user.name=Jido Factory",
    "-c",
    "user.email=factory@example.invalid",
    "-c",
    "core.hooksPath=/dev/null",
    "-c",
    "commit.gpgsign=false"
  ]

  @doc "Runs one git command. Returns `{:ok, trimmed_output}` or `{:error, {command, code, output}}`."
  def run(cwd, args) do
    case System.cmd("git", @identity ++ args, cd: cwd, stderr_to_stdout: true) do
      {output, 0} -> {:ok, String.trim(output)}
      {output, code} -> {:error, {hd(args), code, String.slice(String.trim(output), 0, 600)}}
    end
  end

  @doc "Makes a repository with one commit on `main`."
  def init(path) do
    File.rm_rf!(Path.dirname(path))
    File.mkdir_p!(path)

    File.write!(
      Path.join(path, "README.md"),
      "# Project\n\nThe BeamWeaver factory delivers each work order to this repository.\n"
    )

    with {:ok, _} <- run(path, ["init", "-q", "-b", "main"]),
         {:ok, _} <- run(path, ["add", "-A"]),
         {:ok, _} <- run(path, ["commit", "-q", "-m", "Start the project"]) do
      :ok
    end
  end

  def head(path), do: run(path, ["rev-parse", "HEAD"])
  def short(sha), do: String.slice(sha, 0, 7)

  @doc "The last commits of the branch, oldest first, in the shape of the branch rail."
  def log(path) do
    with {:ok, output} <- run(path, ["log", "-8", "--reverse", "--format=%h%x09%s"]) do
      for line <- String.split(output, "\n", trim: true) do
        [sha, subject] = String.split(line, "\t", parts: 2)

        %{
          sha: sha,
          repo: "project",
          branch: "main",
          state: "outside",
          outside: true,
          msg: subject,
          t: 0.0
        }
      end
    end
  end
end
