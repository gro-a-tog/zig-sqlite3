# Moving to a new SQLite release

`build.zig.zon` pins one commit of the
[sqlite](https://github.com/gro-a-tog/sqlite) package, which holds the
amalgamation of one SQLite release. An update changes that commit, and the
tests say what else has to change.

1. Take the new release into the sqlite package, as the "Taking a new
   release" section of its README says.
2. Change the pin:

   ```sh
   zig fetch --save=sqlite git+https://github.com/gro-a-tog/sqlite#<commit>
   ```

3. Run `zig build test`. Work through what it reports, in this order:
   - **`sqlite3.h and src/upstream.zig disagree`.** Each line says `added`,
     `removed` or `changed`, with the declaration.
     - For `added`, add an entry to `entries` in `src/upstream.zig`. Bind
       the declaration in the Zig layer, name the std declaration that
       replaces it, or mark it `not_compiled` or `unbound`. Otherwise give
       the reason nothing in Zig corresponds to it.
     - For `removed`, delete the entry and what it was bound to.
     - For `changed`, replace the entry's text with the new declaration.
       Then read the Zig function it is bound to against the new signature.
   - **A compile error in the Zig layer.** A signature changed in a way the
     wrapper cannot absorb. Fix the wrapper.
   - **`the library lacks` or `the library defines`.** A function moved in
     or out of the default build. Change its entry.
   - **The other tests in `src/upstream.zig`.** Each names the Zig
     declaration, value or doc comment that no longer matches its entry.
4. Read SQLite's release notes for changes in behavior that a header cannot
   show.
5. Run `zig build lint`.
6. Update the SQLite version in the first paragraph of `README.md`.
