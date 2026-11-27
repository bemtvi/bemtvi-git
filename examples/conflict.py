"""Shapes — a sample file left mid-merge, for :GitConflict (examples/init.lua, step 5).

It is committed WITH its conflict markers on purpose; nothing imports it. The awkward
cases a conflict view has to get right are all here:

Heading in a docstring
=======

  - the "=======" above is a setext underline outside any conflict: plain text;
  - conflict 1 is diff3 style (a ||||||| base section) and its sides differ in length;
  - conflict 2 has an empty ours side, conflict 3 an empty theirs side;
  - conflicts 4 and 5 are one line apart;
  - lines of eight '=' or '>' at the start of a line inside a side (conflict 2) are
    content, not markers;
  - wide characters (形, ✓) and a long line that runs past the window.
"""

import math
from dataclasses import dataclass


<<<<<<< HEAD
@dataclass(frozen=True)
class Shape:
||||||| merged common ancestors
class Shape:
=======
@dataclass
class Shape:
    """A plane figure. Mutable, so a drawing can drag it around."""

    name: str = "形"
>>>>>>> feature/drag-shapes
    def area(self) -> float:
        raise NotImplementedError

    def describe(self) -> str:
        return f"{type(self).__name__} with area {self.area():.2f}"


<<<<<<< HEAD
=======
class Point(Shape):
    """A shape with no area, for snapping.

The two lines below start the line, like markers, but are eight characters long:
========
>>>>>>>> so they are this docstring's text, not the end of the conflict
    """

    def area(self) -> float:
        return 0.0


>>>>>>> feature/drag-shapes
@dataclass(frozen=True)
class Circle(Shape):
    radius: float

    def area(self) -> float:
<<<<<<< HEAD
        return math.pi * self.radius ** 2

    def circumference(self) -> float:
        return 2 * math.pi * self.radius
=======
>>>>>>> feature/drag-shapes


@dataclass(frozen=True)
class Rect(Shape):
<<<<<<< HEAD
    width: float
    height: float
=======
    w: float
    h: float
    label: str = "✓ checked"
>>>>>>> feature/drag-shapes
    # one common line between conflicts 4 and 5
<<<<<<< HEAD
    def area(self) -> float:
        return self.width * self.height
=======
    def area(self) -> float:
        return self.w * self.h  # a long line, to see the panes scroll sideways together: lorem ipsum dolor sit amet, consectetur adipiscing elit
>>>>>>> feature/drag-shapes


def total_area(shapes: list[Shape]) -> float:
    return sum(s.area() for s in shapes)
