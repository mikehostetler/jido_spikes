defmodule Jido.Blueprint.Layout do
  @moduledoc """
  Makes the view data of a Blueprint.

  A Blueprint stores only positions, and it can store none. This module
  gives each unplaced part an automatic position, then derives all other
  view data from the positions and the structure:

    * a belt for each flow, with square corners
    * a hand-off belt from a step with `to:` to the first step of that flow
    * the direction in which each queue stacks
    * a rectangle for each zone
    * a rework lane for a gate with `on_reject:`
    * a rail for each branch, and the step that drops commits on it

  The result is plain data. `Jason` can encode it for a canvas.
  """

  alias Jido.Blueprint

  @gap 2
  @row 3
  @first 2
  @last 18
  @spacing 0.36
  @rail 6.8
  @source_colors ["#e8c547", "#c9a0ff", "#8fb85a", "#5b8def", "#e5686c"]
  @zone_colors ["91,141,239", "216,137,74", "164,139,240", "63,181,165"]

  @spec build(Blueprint.t()) :: map()
  def build(%Blueprint{} = blueprint) do
    at = positions(blueprint)
    flows = Blueprint.flows(blueprint)
    lines = Map.new(flows, &{&1.id, line(&1, at)})
    branches = Enum.filter(Blueprint.parts(blueprint), &(&1.kind == :branch))
    rework = rework(flows, at)

    %{
      at: Map.new(at, fn {id, {x, y}} -> {id, [x, y]} end),
      belts:
        Map.new(flows, fn flow ->
          {flow.id, %{flow: lines[flow.id].points, handoff: handoff(flow, flows, at)}}
        end),
      queues:
        Map.new(
          Enum.flat_map(flows, fn flow ->
            for {id, dir} <- lines[flow.id].queues, do: {id, %{dir: dir, sp: @spacing}}
          end)
        ),
      colors:
        blueprint
        |> Blueprint.parts()
        |> Enum.filter(&(&1.kind == :source))
        |> Enum.with_index()
        |> Map.new(fn {source, i} -> {source.id, Enum.at(@source_colors, rem(i, 5))} end),
      rework: rework,
      rails: rails(blueprint, branches, at),
      zones: zones(blueprint, at, lines, rework)
    }
  end

  @doc "Travel time between two parts, at the speed that the canvas moves an item."
  def travel(layout, from, to) do
    with [x0, y0] <- layout.at[from], [x1, y1] <- layout.at[to] do
      (abs(x1 - x0) + abs(y1 - y0)) / 2.6 + 0.25
    else
      _ -> 1.0
    end
  end

  # -------------------------------------------------------------- positions

  # Stored positions first. Then each unplaced part gets an automatic one.
  defp positions(blueprint) do
    stored = blueprint.layout

    {at, _cursor} =
      Enum.reduce(blueprint.zones, {stored, 2}, fn zone, {at, cursor} ->
        flows = Enum.filter(zone.parts, &(&1.kind == :flow))
        top = cursor

        {at, cursor} =
          Enum.reduce(flows, {at, cursor}, fn flow, {at, cursor} ->
            if Enum.any?(flow.steps, &Map.has_key?(at, &1.id)),
              do: {follow(flow.steps, at), cursor},
              else: serpentine(flow.steps, at, cursor)
          end)

        others = Enum.reject(zone.parts, &(&1.kind == :flow))
        at = auto(at, Enum.filter(others, &(&1.kind == :source)), fn i -> {0, top + i} end)
        at = pool(at, flows)

        at =
          auto(at, Enum.filter(others, &(&1.kind == :agent)), fn i ->
            {1.5 + i * 2, cursor - @row + 1.4}
          end)

        at =
          auto(at, Enum.filter(others, &(&1.kind == :store)), fn i ->
            {17 - i * 2.5, cursor - @row + 1.35}
          end)

        at =
          auto(at, Enum.filter(others, &(&1.kind == :branch)), fn i ->
            {12, cursor - 1 + i * 1.2}
          end)

        {at,
         if(flows == [] and Enum.any?(others, &(&1.kind == :branch)),
           do: cursor + 2,
           else: cursor + 1
         )}
      end)

    at
  end

  defp auto(at, parts, place) do
    parts
    |> Enum.reject(&Map.has_key?(at, &1.id))
    |> Enum.with_index()
    |> Enum.reduce(at, fn {part, i}, at -> Map.put(at, part.id, place.(i)) end)
  end

  # A flow with no stored position: rows that go right, then left, then right.
  defp serpentine(steps, at, y) do
    per_row = div(@last - @first, @gap) + 1

    at =
      steps
      |> Enum.with_index()
      |> Enum.reduce(at, fn {step, i}, at ->
        row = div(i, per_row)
        col = rem(i, per_row)
        x = if rem(row, 2) == 0, do: @first + col * @gap, else: @last - col * @gap
        Map.put(at, step.id, {x, y + row * @row})
      end)

    {at, y + (div(length(steps) - 1, per_row) + 1) * @row}
  end

  # A flow with some stored positions: an unplaced step goes after the step before it.
  defp follow(steps, at) do
    {at, _last, _dir} =
      Enum.reduce(steps, {at, nil, {1, 0}}, fn step, {at, last, {dx, dy} = dir} ->
        case {at[step.id], last} do
          {nil, nil} ->
            {Map.put(at, step.id, {@first, 2}), {@first, 2}, dir}

          {nil, {x, y}} ->
            {Map.put(at, step.id, {x + dx * @gap, y + dy * @gap}), {x + dx * @gap, y + dy * @gap},
             dir}

          {point, nil} ->
            {at, point, dir}

          {{x, y} = point, {lx, ly}} ->
            {at, point, approach(dir, {lx, ly}, {x, y})}
        end
      end)

    at
  end

  # The Agent that holds a limit stands at the admission gate of its flow.
  defp pool(at, flows) do
    Enum.reduce(flows, at, fn
      %{admit: agent, steps: [first, second | _]}, at when not is_nil(agent) ->
        {x0, y0} = at[first.id]
        {x1, _} = at[second.id]
        Map.put_new(at, agent, {(x0 + x1) / 2, Float.round(y0 + 0.78, 2)})

      _flow, at ->
        at
    end)
  end

  # ------------------------------------------------------------------ belts

  # The belt of a flow goes through the steps of its main path. A turn is a
  # square corner. Each queue stacks toward the point before it.
  defp line(flow, at) do
    ids = Blueprint.path(flow)
    kinds = Map.new(flow.steps, &{&1.id, &1.kind})
    {x, y} = at[hd(ids)]
    start = {x - 1.5, y}

    {points, queues, _dir} =
      Enum.reduce(ids, {[start], %{}, {1, 0}}, fn id,
                                                  {[{ax, ay} = a | _] = points, queues,
                                                   {dx, _dy} = dir} ->
        {bx, by} = b = at[id]

        {points, before, dir} =
          cond do
            a == b ->
              {points, a, dir}

            ax == bx or ay == by ->
              {[b | points], a, unit({bx - ax, by - ay})}

            # A horizontal move that reverses the belt would run back over it.
            dx != 0 and sign(bx - ax) == -dx ->
              {[b, {ax, by} | points], {ax, by}, unit({bx - ax, 0})}

            true ->
              {[b, {bx, ay} | points], {bx, ay}, unit({0, by - ay})}
          end

        queues =
          if kinds[id] == :queue,
            do:
              Map.put(
                queues,
                id,
                Tuple.to_list(unit({elem(before, 0) - bx, elem(before, 1) - by}))
              ),
            else: queues

        {points, queues, dir}
      end)

    %{points: points |> Enum.reverse() |> Enum.map(&Tuple.to_list/1), queues: queues}
  end

  # A step with `to:` sends its items to the first step of another flow.
  defp handoff(flow, flows, at) do
    main = Blueprint.path(flow)
    last = List.last(main)

    with %{to: target} <- Enum.find(flow.steps, &(&1.id == last)),
         %{steps: [first | _]} <- Enum.find(flows, &(&1.id == target)) do
      {sx, sy} = at[last]
      {tx, ty} = at[first.id]
      mid = tx - @gap
      [[sx, sy], [mid, sy], [mid, ty], [tx, ty]] |> Enum.dedup()
    else
      _ -> []
    end
  end

  defp rework(flows, at) do
    with %{id: gate, on_reject: target} <-
           flows |> Enum.flat_map(& &1.steps) |> Enum.find(&Map.has_key?(&1, :on_reject)) do
      {gx, gy} = at[gate]
      {tx, ty} = at[target]
      mid = if gy == ty, do: gy - 1.3, else: (gy + ty) / 2
      %{from: gate, to: target, path: [[gx, gy], [gx, mid], [tx, mid], [tx, ty]]}
    else
      _ -> nil
    end
  end

  defp rails(_blueprint, [], _at), do: nil

  defp rails(blueprint, branches, at) do
    zone = hd(branches).zone
    drop = Enum.find(Blueprint.steps(blueprint), &(&1[:to] == zone))
    x0 = branches |> Enum.map(&elem(at[&1.id], 0)) |> Enum.min()

    %{
      x0: x0,
      x1: x0 + @rail,
      y: Map.new(branches, &{&1.repo, elem(at[&1.id], 1)}),
      drop: drop && drop.id
    }
  end

  # ------------------------------------------------------------------ zones

  defp zones(blueprint, at, lines, rework) do
    blueprint.zones
    |> Enum.with_index()
    |> Map.new(fn {zone, i} ->
      flows = Enum.filter(zone.parts, &(&1.kind == :flow))
      steps = Enum.flat_map(flows, & &1.steps)
      parts = Enum.reject(zone.parts, &(&1.kind == :flow))

      corners =
        for flow <- flows,
            [x, y] <- lines[flow.id].points,
            do: {x - 0.4, y - 0.4, x + 0.4, y + 0.4}

      lane =
        if rework && Enum.any?(steps, &(&1.id == rework.from)),
          do: for([x, y] <- rework.path, do: {x - 0.3, y - 0.5, x + 0.3, y + 0.3}),
          else: []

      boxes = Enum.map(steps ++ parts, &extent(&1, at[&1.id])) ++ corners ++ lane
      x0 = boxes |> Enum.map(&elem(&1, 0)) |> Enum.min()
      y0 = boxes |> Enum.map(&elem(&1, 1)) |> Enum.min()
      x1 = boxes |> Enum.map(&elem(&1, 2)) |> Enum.max()
      y1 = boxes |> Enum.map(&elem(&1, 3)) |> Enum.max()
      admits? = Enum.any?(flows, &Map.get(&1, :admit))
      only_branches? = flows == [] and parts != [] and Enum.all?(parts, &(&1.kind == :branch))

      rgb =
        cond do
          only_branches? -> "76,195,138"
          admits? -> "200,208,222"
          true -> Enum.at(@zone_colors, rem(i, length(@zone_colors)))
        end

      {zone.id,
       %{
         rect: [x0 - 0.1, y0 - 0.1, x1 + 0.1, y1 + 0.1],
         rgb: rgb,
         soft: admits?,
         # The rail label is at the left of a branch zone, so its title goes to the right.
         title: if(only_branches?, do: [x1 - 3.6, y0 + 0.42], else: [x0 + 0.2, y1 - 0.08])
       }}
    end)
  end

  # The floor space that one part needs, with room for its label.
  defp extent(%{kind: kind}, {x, y}) when kind in [:station, :gate],
    do: {x - 0.7, y - 1.15, x + 0.7, y + 1.0}

  defp extent(%{kind: :queue}, {x, y}), do: {x - 1.7, y - 0.8, x + 1.7, y + 1.0}
  defp extent(%{kind: :sink}, {x, y}), do: {x - 0.6, y - 0.95, x + 1.6, y + 1.0}
  defp extent(%{kind: :source}, {x, y}), do: {x - 0.5, y - 0.5, x + 0.5, y + 0.5}
  defp extent(%{kind: :branch}, {x, y}), do: {x - 1.9, y - 0.75, x + @rail + 0.4, y + 0.6}
  defp extent(_part, {x, y}), do: {x - 0.7, y - 0.85, x + 0.7, y + 0.85}

  # The direction in which a belt arrives at `b`, with the corner rule of `line/2`.
  defp approach(dir, a, a), do: dir
  defp approach(_dir, {ax, ay}, {bx, by}) when ax == bx or ay == by, do: unit({bx - ax, by - ay})

  defp approach({dx, _dy}, {ax, _ay}, {bx, _by}) when dx != 0 and (bx - ax) * dx < 0,
    do: {sign(bx - ax), 0}

  defp approach(_dir, {_ax, ay}, {_bx, by}), do: {0, sign(by - ay)}

  defp sign(n) when n > 0, do: 1
  defp sign(n) when n < 0, do: -1
  defp sign(_), do: 0

  defp unit({dx, dy}) when abs(dx) >= abs(dy), do: {sign(dx), 0}
  defp unit({_dx, dy}), do: {0, sign(dy)}
end
