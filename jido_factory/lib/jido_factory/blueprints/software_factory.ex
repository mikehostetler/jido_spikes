defmodule JidoFactory.Blueprints.SoftwareFactory do
  @moduledoc """
  The demo Blueprint: planning and maintenance intake feed one factory line,
  and the line ends as Git commits on repository branches.
  """
  use Jido.Blueprint, name: "software_factory", revision: 3

  alias JidoFactory.Agents.{Foreman, Monitor}
  alias JidoFactory.Stations
  alias JidoFactory.Stores

  types do
    item(:idea, fields: [:text, :source])
    item(:plan, resource: Stores.Plan)
    item(:signal, fields: [:type, :repo, :text])
    item(:case, resource: Stores.Case)
    item(:order, resource: Stores.WorkOrder)
    item(:commit, external: :git)
  end

  zone :planning, name: "Planning" do
    source(:ideas, emits: :idea, signal: "idea.received")
    source(:chat, emits: :idea, signal: "chat.prompt")
    store(:plans, type: :plan)

    flow :plan_cycle, accepts: :idea do
      queue(:ideaq,
        name: "Idea inbox",
        records: "Idea, chat prompt",
        doc: "An idea or a chat prompt waits for a planning workshop."
      )

      station(:workshop,
        action: Stations.Workshop,
        by: :person,
        operator: "Person with a planning agent",
        converts: :plan,
        records: "PlanStepRun, Playbook step",
        doc:
          "A planning workflow changes one idea into a draft plan: an objective, an epic, and tickets with checkable results."
      )

      gate(:approve,
        name: "Approve plan",
        await: "plan.approval",
        then: Stations.PublishTickets,
        by: :person,
        outcomes: ["approve"],
        splits: :order,
        to: :line,
        records: "PlanRevision, PlanItem",
        doc:
          "A person approves the plan revision. Each approved ticket is published to the backlog as one work order."
      )
    end
  end

  zone :intake, name: "Maintenance intake · Hozen" do
    source(:issues, emits: :signal, signal: "github.issue.observed", connect: Jido.Connect.GitHub)

    source(:deps,
      emits: :signal,
      signal: "github.dependency.update",
      connect: Jido.Connect.GitHub
    )

    source(:security,
      emits: :signal,
      signal: "github.security.advisory",
      connect: Jido.Connect.GitHub
    )

    agent(:monitor, module: Monitor, starts: :intake, routes: ["factory.observe"])
    store(:cases, type: :case)

    flow :intake, accepts: :signal do
      queue(:inbox,
        name: "Signal inbox",
        owner: :monitor,
        records: "Signal",
        doc: "Observations from GitHub: issues, dependency updates, and security advisories."
      )

      station(:collect,
        action: Stations.Collect,
        by: :agent,
        operator: "Automation actor (Hozen)",
        slots: 2,
        converts: :case,
        merges: :signal,
        records: "EvidenceCollection, MaintenanceCase",
        doc: "Hozen records evidence for each signal and groups related signals into one case."
      )

      queue(:triageq,
        name: "Triage queue",
        owner: :monitor,
        records: "MaintenanceCase (open)",
        doc:
          "Cases wait for a maintainer. A case is not factory work until triage makes a repair order."
      )

      gate(:triage,
        await: "case.triage",
        then: Stations.Triage,
        by: :person,
        outcomes: ["order", "defer", "close"],
        converts: :order,
        to: :line,
        otherwise: :bin,
        records: "Assessment, MaintenanceCase",
        doc:
          "A maintainer decides: make a repair order, defer the case, or close it with no order."
      )

      sink(:bin,
        name: "No order",
        records: "MaintenanceCase (deferred or closed)",
        doc: "Cases that triage deferred or closed. They do not enter the factory."
      )
    end
  end

  zone :floor, name: "Factory floor" do
    agent(:foreman,
      module: Foreman,
      limit: 4,
      routes: ["factory.admit", "factory.release", "factory.limit"]
    )

    store(:orders, type: :order)

    flow :line, accepts: :order, admit: :foreman do
      queue(:ready,
        name: "Ready queue",
        owner: :foreman,
        records: "WorkOrder (admitted)",
        doc:
          "Orders from plans and from cases wait in one queue. The Foreman admits the first order when work in progress is below the limit."
      )

      station(:prepare,
        action: Stations.Prepare,
        by: :agent,
        records: "Run, RunTarget",
        doc: "The Run starts here. It records the base revision of each target branch."
      )

      station(:design,
        action: Stations.Design,
        by: :agent,
        records: "Artifact (approach)",
        doc: "The assignee selects an approach within the limits of the order."
      )

      station(:implement,
        action: Stations.Implement,
        by: :agent,
        slots: 2,
        records: "Artifact (candidate)",
        doc: "The assignee makes a candidate in a separate workspace. A stop keeps its slot."
      )

      station(:check,
        action: Stations.Check,
        by: :agent,
        records: "Artifact (check evidence)",
        doc: "Checks record the behavior of the candidate and its source revision."
      )

      station(:audit,
        action: Stations.Audit,
        by: :agent,
        since: 4,
        records: "Artifact (audit evidence)",
        doc:
          "Added by Blueprint revision 4. Items that started on revision 3 pass this station and do not stop."
      )

      queue(:reviewq,
        name: "Review queue",
        owner: :foreman,
        records: "Run (waits for review)",
        doc: "Candidates wait for a reviewer. This work is in the work-in-progress count."
      )

      gate(:review,
        await: "work.review",
        then: Stations.Review,
        by: :person,
        outcomes: ["approve", "reject"],
        on_reject: :implement,
        records: "WorkReview, ReviewTarget, ReviewEvidence",
        doc:
          "A reviewer decides on one exact candidate and target. A changed candidate needs a new decision."
      )

      station(:deliver,
        action: Stations.Deliver,
        by: :agent,
        effect: true,
        emits: :commit,
        to: :repos,
        records: "DeliveryReceipt",
        doc:
          "The output of the factory: one Git commit on the target branch of each repository. One receipt for each effect key."
      )

      station(:verify,
        action: Stations.Verify,
        by: :agent,
        records: "Verification",
        doc:
          "Fresh evidence, read from the branch, confirms the commit. This closes a maintenance case."
      )

      gate(:accept,
        await: "work.acceptance",
        then: Stations.Accept,
        by: :person,
        outcomes: ["accept"],
        records: "WorkAcceptance",
        doc:
          "The acceptor decides if the result meets the acceptance criteria. This completes a plan ticket."
      )

      sink(:done, name: "Accepted", records: "WorkOrder (accepted)", doc: "Completed orders.")
    end
  end

  zone :repos, name: "Repository branches" do
    branch(:jido, name: "jido · main", repo: "jido", ref: "main", connect: Jido.Connect.GitHub)

    branch(:jido_signal,
      name: "jido_signal · main",
      repo: "jido_signal",
      ref: "main",
      connect: Jido.Connect.GitHub
    )
  end

  # View data. A part with no place gets an automatic position: the Foreman
  # stands at the admission gate of its flow.
  layout do
    place(:ideas, at: {0, 0})
    place(:chat, at: {0, 2})
    place(:plans, at: {5, 2.05})
    place(:ideaq, at: {1.7, 1})
    place(:workshop, at: {3.5, 1})
    place(:approve, at: {6, 1})

    place(:issues, at: {0, 4})
    place(:deps, at: {0, 5})
    place(:security, at: {0, 6})
    place(:monitor, at: {2.2, 6.6})
    place(:cases, at: {4, 6.6})
    place(:inbox, at: {1.7, 5})
    place(:collect, at: {3.2, 5})
    place(:triageq, at: {5.3, 5})
    place(:triage, at: {6.6, 5})
    place(:bin, at: {6.6, 7})

    place(:orders, at: {14, 7.55})
    place(:ready, at: {10, 3})
    place(:prepare, at: {12, 3})
    place(:design, at: {14, 3})
    place(:implement, at: {16, 3})
    place(:check, at: {16, 6})
    place(:audit, at: {14, 6})
    place(:reviewq, at: {12, 6})
    place(:review, at: {10, 6})
    place(:deliver, at: {12, 9})
    place(:verify, at: {14, 9})
    place(:accept, at: {16, 9})
    place(:done, at: {18, 9})

    place(:jido, at: {12, 10.9})
    place(:jido_signal, at: {12, 12.1})
  end
end
