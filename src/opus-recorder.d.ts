declare module 'opus-recorder' {
  export default class Recorder {
    constructor(config: Record<string, unknown>);
    ondataavailable: (data: Uint8Array) => void;
    onstop: () => void;
    start(): Promise<void>;
    stop(): void;
    close(): void;
  }
}
