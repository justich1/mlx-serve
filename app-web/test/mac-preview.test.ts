import { describe, expect, it } from "vitest";
import { macPreview } from "../src/lib/core/mac-preview";
describe("Mac preview formats", () => {
  it("uses explicit passive media types, not active content or arbitrary extensions", () => {
    expect(macPreview("photo.PNG")).toEqual({kind:"image",mime:"image/png"});
    expect(macPreview("song.wav")).toEqual({kind:"audio",mime:"audio/wav"});
    expect(macPreview("film.mp4")).toEqual({kind:"video",mime:"video/mp4"});
    for (const name of ["image.svg","index.html","a.pdf","a.png.html","constructor","a.__proto__"]) expect(macPreview(name)).toBeUndefined();
  });
});
