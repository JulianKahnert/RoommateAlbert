# Issue tracker: the maintainer's private notes

Specs and tickets for this repo live in the maintainer's private notes, not in GitHub Issues (issues are disabled on this repository). An agent without access to those notes (a cloud session, CI, a contributor's checkout) asks the maintainer instead of looking for a ticket or creating one.

## Conventions

- **A spec** says what one feature builds and is finished when its tickets close. It is written in English in the private notes.
- **A ticket** is one slice of a spec, kept in the private notes next to it.
- **Pull requests** are the only public surface: work is proposed and reviewed there. A bare `#42` is a pull request.
- **Hard-to-reverse decisions** that bind code beyond one feature become an ADR in the private notes; the spec itself is never an ADR.
