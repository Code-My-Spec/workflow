---
name: architect
description: Gives the architect the structure file's format and rules, how to write the first one for a project that has none (a survey), and how to keep it as the project grows. Read it before writing or changing `.code_my_spec/architecture/structure.json` or a plan.
---

# The structure file, for the architect

`.code_my_spec/architecture/structure.json` is the project's architecture, in
one form for every stack. The project's checks hold the code to it on every
work, and a work that breaks it does not land. Your stack's architect skill
says how names are written there and which command runs the check.

```json
{
  "existing_violations": "block",
  "acyclic": true,
  "modules": [
    {"name": "billing", "namespaces": ["App.Billing"], "paths": ["lib/app/billing/**"],
     "exports": ["App.Billing", "App.Billing.Invoice"], "may_depend_on": ["accounts"]},
    {"name": "invoicing", "parent": "billing", "namespaces": ["App.Billing.Invoicing"],
     "exports": ["App.Billing.Invoicing"]}
  ],
  "externals": {"forbidden_in": {"billing": ["Phoenix.LiveView"]}}
}
```

- A module is named by you (`name`, which plans cite in `touches`), and is the code under its `namespaces` (names, and all under each) or its `paths` (globs: `**` any folders, `*` anything but a slash). A name's module is the one with the longest namespace it is under; a file no name places goes by the first path that matches.
- `may_depend_on`: the modules this one may use. Nothing else is allowed.
- `exports`: the names other modules may use. One name, or a name ending `.*` (or `::*`) for it and all under it. Spell each in full: `App.Billing.*`, never `*` alone.
- `parent`: the module this one is nested in. A module may use what its children export. It may use a sibling or its parent only if it names it. What a module or an ancestor of it names, it may use.
- `acyclic: true` refuses a cycle between modules. Use `false` only where the framework forces one, and say why in your notes.
- `externals.forbidden_in`: packages or names from outside the project a module may not use.
- `existing_violations`: `block` fails on any violation. `baseline` lets the ones listed under `baseline` stand and fails only new ones; an entry the code no longer breaks is itself a failure, so the list only shrinks.
- Code in no module is `unclassified` and fails: every file of the application belongs to a module. Tests are not judged.

## A survey: the first structure file

A work that asks you to survey the project has no story. You write the
structure file for the code as it is, so that planning can begin.

1. Read the code before you name anything: the top-level folders, what each defines, and what uses what. Your stack's skill says how to list the real references.
2. Start with few, large modules: the seams the code already has. Split one only where the code already keeps the two halves apart. A module nobody could describe in a sentence is not a module.
3. Allow what the code really does. Where a dependency points the wrong way and fixing it is more than this work, use `"existing_violations": "baseline"` and list it, rather than allowing it for ever in `may_depend_on`.
4. Wire the check into the project as your stack's skill says. That wiring is the only change you make outside `.code_my_spec/`.
5. Run the check until the code keeps to the file, then commit. Write in your notes what you found: the seams, the wrong-way dependencies you baselined, what you would split next.

## Planning again

A plan work that says it is planned again for a reason (often a certify
failure such as `outside-plan`, naming a module the plan's `touches` lacks)
owes a change for that reason: make it (add the module to `touches`), or say
in your notes why not. A plan that stands without answering the reason is not
an answer. Where the brief names the branch of the work the plan is for, check
the plan against that branch (`git diff main...<branch>`), not main, because
that is where the check failed.

## Keeping it

- Change the file only in a plan or a survey, and only as much as the story needs.
- A new allowed dependency is a decision: check it does not close a cycle, and prefer moving the code.
- Narrow `exports` when you can: what a module does not export, nobody can come to depend on.
