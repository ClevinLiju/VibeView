# My Fragments — design

**Why:** a user who reuses the same custom group wants it one click away in the library sidebar.

**Approach (agreed):** a "My Fragments" section at the top of the library sidebar, a [+] menu (Save as Fragment…,
From SMILES…), right-click a user fragment for Rename… / Set Attachment Point… / Delete, right-click a built-in
fragment for Add to My Fragments (pin). Stored in `~/Library/Application Support/VibeView/Fragments/` (one JSON per
fragment; pins in UserDefaults), shared by all windows.

**Attachment point (user chose "both"):**
- Saving with exactly one hydrogen selected: the whole structure is saved and that hydrogen marks the attachment
  (its heavy neighbour is the anchor, the hydrogen is replaced on use).
- Saving a selection cut out of a bigger structure: the selected atoms are saved; the first bond cut by the selection
  becomes the attachment (a hydrogen is put on the anchor along the cut bond); any other cut bonds are capped with H.
- Otherwise: the existing guess (first carbon with a hydrogen, else first heavy atom with one).
- Right-click ▸ Set Attachment Point…: pick the anchor among the fragment's heavy atoms that carry a hydrogen; the
  thumbnail shows the new stub.

**Non-goals:** folders/categories of user fragments; sharing/export; editing a saved fragment's geometry.
