# Contributing to DSH Pocket iOS

Thank you for your interest in contributing! This project is a SwiftUI-based iOS app for managing Daily Standup Health. Please read the following guidelines before submitting your contribution.

## Code Style and Conventions

### Swift Best Practices
- Use `async/await` instead of completion handlers when possible.
- Prefer value types (structs, enums) over reference types (classes) where appropriate.
- Keep functions short and focused on a single responsibility.
- Use descriptive property names; avoid magic numbers or strings — use constants or computed properties.
- Mark `@MainActor` methods appropriately to avoid concurrency issues.

### SwiftUI Guidelines
- Prefer reusable components and modifiers that are testable.
- Avoid hard-coding sizes; prefer `.frame(width:height:)`, `.aspectRatio(...)`, or relative sizing.
- Use `@EnvironmentObject` for data passed from the global app state.
- Keep views pure: no side effects outside of SwiftUI modifiers (e.g., network calls should use `Task`).

## Testing Guidelines

- Write unit tests for business logic in separate `Test*` classes.
- Use `MockDataController` or isolated test data to avoid external dependencies during testing.
- Prefer XCTest over other frameworks for native iOS development.
- Ensure all public APIs have corresponding tests where possible.

## Commit Guidelines

### Format: `[type]: [description]`

Types:
- `feat`: A new feature
- `fix`: A bug fix
- `docs`: Documentation only changes
- `style`: Changes that do not affect the meaning of the code (white-space, formatting, missing semi-colons, etc.)
- `refactor`: A code change that neither fixes a bug nor adds a feature
- `test`: Adding missing tests or correcting existing tests
- `chore`: Changes to the build process or auxiliary tools

**Examples:**
```bash
git commit -m "feat: implement daily summary view"
git commit -m "fix: resolve crash when refreshing data"
git commit -m "style: sort imports in NetworkController.swift"
git commit -m "chore: update dependency SwiftLint to latest version"
```

### Conventional Commits Standard (optional but recommended):
Use semantic versioning for changelogs. Include breaking changes and feature notes in the commit messages for automatic release notes generation.

## Pull Request Process

1. Fork the repository and create a new branch:
   ```bash
   git checkout -b feature/YourFeatureName
   ```
2. Make your changes, ensuring they follow this project's style guide.
3. Write or update tests as needed.
4. Submit a pull request with a clear description of what the PR does and why.

## Code Review Checklist (for reviewers)

- [ ] Does the code pass all existing and new unit tests?
- [ ] Are there any new features that need to be documented?
- [ ] Is the commit message formatted correctly?
- [ ] Does the PR address a single focused change or issue?
- [ ] Is there clear separation between concerns (UI vs business logic)?

## Reporting Bugs

Please file bugs on the GitHub issues page with the following information:
- A clear description of what you were doing when the bug occurred.
- Steps to reproduce the bug (if applicable).
- Expected vs actual behavior.
- Environment details (iOS version, device model, SwiftLint/SwiftUI version).

## Questions or Need Help?

Feel free to open an issue for any questions about contributing! We welcome all contributions — code, documentation, bug reports, etc.

Thank you for helping make DSH Pocket iOS better! 🚀
