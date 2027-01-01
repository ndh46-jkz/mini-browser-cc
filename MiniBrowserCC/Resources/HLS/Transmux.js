// One context per rendition. No DOM or network APIs.
const mux = new Transmuxer({ remux: true });
let fragments, first = true;
mux.on('data', segment => {
    if (first) fragments.push(segment.initSegment);
    first = false;
    fragments.push(segment.data);
});
function convert(input) {
    fragments = [];
    mux.push(input);
    mux.flush();
    const size = fragments.reduce((sum, part) => sum + part.length, 0);
    const output = new Uint8Array(size);
    let offset = 0;
    for (const part of fragments) {
        output.set(part, offset);
        offset += part.length;
    }
    fragments = null;
    return output;
}
