/** Only passive, browser-supported media can be opened from a shared file. */
const formats: Record<string, { kind: "image" | "audio" | "video"; mime: string }> = {
  png: {kind:"image",mime:"image/png"}, jpg: {kind:"image",mime:"image/jpeg"}, jpeg: {kind:"image",mime:"image/jpeg"},
  webp: {kind:"image",mime:"image/webp"}, gif: {kind:"image",mime:"image/gif"}, avif: {kind:"image",mime:"image/avif"},
  wav: {kind:"audio",mime:"audio/wav"}, mp3: {kind:"audio",mime:"audio/mpeg"}, flac: {kind:"audio",mime:"audio/flac"},
  m4a: {kind:"audio",mime:"audio/mp4"}, aac: {kind:"audio",mime:"audio/aac"}, ogg: {kind:"audio",mime:"audio/ogg"},
  mp4: {kind:"video",mime:"video/mp4"}, mov: {kind:"video",mime:"video/quicktime"}, webm: {kind:"video",mime:"video/webm"},
};
export function macPreview(name: string) {
  const ext = name.includes(".") ? name.split(".").pop()!.toLowerCase() : "";
  return Object.hasOwn(formats, ext) ? formats[ext] : undefined;
}
