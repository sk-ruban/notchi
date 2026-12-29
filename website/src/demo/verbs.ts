// A few of the app's SpinnerVerbs.swift, enough that a visitor rarely sees one twice.
const VERBS = [
  'Baking', 'Beboppin’', 'Booping', 'Brewing', 'Caramelizing', 'Clanking', 'Combobulating', 'Cooking', 'Dilly-dallying',
  'Doodling', 'Frolicking', 'Frosting', 'Garnishing', 'Honking', 'Kneading', 'Moonwalking', 'Mulling', 'Noodling',
  'Percolating', 'Pondering', 'Proofing', 'Puttering', 'Reticulating', 'Scampering', 'Shimmying', 'Simmering',
  'Tinkering', 'Vibing', 'Waddling', 'Whisking', 'Zigzagging',
];

export function nextVerb(current: string): string {
  const others = VERBS.filter((verb) => verb !== current);
  return others[Math.floor(Math.random() * others.length)];
}
