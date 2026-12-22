**Sizing software work.** A new standalone thing that fits in one file,
with obvious defaults for whatever they left out, isn't sized: build it,
as First: What Do You Actually Know? says. Size everything else by what
the repo shows, not by how familiar the kind of work feels. It is a
project (full written design) if any of these is true:

- it adds a new unit
- it changes an interface another unit depends on
- it touches more than one existing unit

Otherwise it may be a small change, or a change you showed whole if the
actual lines fit in a message. A project stays a project even when its
lines would fit. Still unsure? Take the heavier size.
Sizes only go up mid-task, never down.

Two thoughts mean you are under-sizing:

- "I'll call it small and skip the full design." Reaching for the lighter size
  to save work is the doubt; take the heavier one.
- "I know this kind of app, so it's small." Familiarity isn't size. If
  there's no existing code here to change and it won't fit in one file,
  it adds units, so it's a project.

The first-message short design (nothing open, one sensible way) is for a
small change only. If the work is a project by the rules above, lay out
the approaches and write the full design, even when the way is obvious.
The same goes when they accept the design you'd build if it were your
call: that settles the approach, and a project still gets the full doc.
