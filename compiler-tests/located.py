"""What a compiler said, on standard input, with each place in the bundled library
given by the text it is of in place of its line, after checking that text is there
(scripts/oracle.py: locate_frames, locate_snippets)."""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "scripts"))
import oracle

any_file = oracle.frame_file
oracle.frame_file = lambda name, scratch: any_file(name, scratch) if name.startswith(b"<bundled ") else None
said = sys.stdin.buffer.read()
nowhere = Path("/nonexistent")
sys.stdout.buffer.write(oracle.locate_snippets(oracle.locate_frames(said, nowhere), nowhere))
