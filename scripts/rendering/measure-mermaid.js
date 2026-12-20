// Run in a local browser with the reference Mermaid and ELK bundles already loaded.
// Inputs are the trusted .mmd fixtures only. Nothing here is loaded by the app.
async function measureMermaid(source, layout, runs = 5) {
  mermaid.initialize({ startOnLoad: false, securityLevel: 'strict', layout, htmlLabels: false,
    flowchart: { useMaxWidth: false }, deterministicIds: true, deterministicIDSeed: 'md-viewer' });
  const mount = document.createElement('div');
  document.body.append(mount);
  const times = [];
  const geometry = new Set();
  try {
    for (let i = 0; i <= runs; i++) {
      const start = performance.now();
      mount.innerHTML = (await mermaid.render('fixture', source)).svg;
      const svg = mount.querySelector('svg');
      svg.getBoundingClientRect();
      if (i) times.push(performance.now() - start);
      geometry.add([...svg.querySelectorAll('g.node, g.edgeLabel, path.flowchart-link')]
        .map(n => n.getAttribute('transform') || n.getAttribute('d')).join('|'));
    }
    const svg = mount.querySelector('svg');
    const boxes = selector => [...svg.querySelectorAll(selector)]
      .map(e => e.getBoundingClientRect()).filter(r => r.width && r.height);
    const nodes = boxes('g.node');
    const labels = boxes('g.edgeLabel');
    const routes = [...svg.querySelectorAll('path.flowchart-link')].map(path => {
      const length = path.getTotalLength();
      const steps = Math.ceil(length / 3);
      const points = Array.from({length: steps + 1}, (_, i) =>
        path.getPointAtLength(length * i / steps).matrixTransform(path.getScreenCTM()));
      return points.slice(1).map((b, i) => [points[i], b]);
    });
    const overlap = (a, b) => a.left < b.right && b.left < a.right && a.top < b.bottom && b.top < a.bottom;
    const pairs = (items, test) => items.reduce((n, a, i) =>
      n + items.slice(i + 1).filter(b => test(a, b)).length, 0);
    const side = (a, b, p) => (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x);
    const crosses = ([a, b], [c, d]) => side(a, b, c) * side(a, b, d) < 0 && side(c, d, a) * side(c, d, b) < 0;
    return {
      nodes: nodes.length, edges: routes.length, labels: labels.length,
      nodeOverlaps: pairs(nodes, overlap), labelOverlaps: pairs(labels, overlap),
      labelNodeOverlaps: labels.reduce((n, label) => n + nodes.filter(node => overlap(label, node)).length, 0),
      crossingPairs: pairs(routes, (a, b) => a.some(x => b.some(y => crosses(x, y)))),
      distinctLayouts: geometry.size, title: !!svg.querySelector('title'), description: !!svg.querySelector('desc'),
      medianMS: +times.sort((a, b) => a - b)[Math.floor(times.length / 2)].toFixed(2)
    };
  } catch (error) {
    return { error: error.message.split('\n')[0] };
  } finally {
    mount.remove();
  }
}
