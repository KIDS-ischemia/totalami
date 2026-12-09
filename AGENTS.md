# Project Guidelines

## Code Style

- Prefer simple, explicit R that another analyst can understand, review, and change manually. Clarity and maintainability take priority over brevity or cleverness.
- Use descriptive names, direct control flow, and readable pipelines. Split complex transformations into named steps; add abstractions only when they remove real duplication or complexity.
- Keep assumptions visible, especially registry provenance, code matching, date boundaries, censoring, and missing/unknown handling. Briefly explain non-obvious domain logic where it is implemented.
- Write code so its intent is understandable from the source itself; do not rely on chat history or agent-specific context to explain important behavior.
- Follow established project patterns when they remain clear and maintainable.
