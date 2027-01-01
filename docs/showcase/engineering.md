# Where should a voice command stop?

I split the voice pipeline into wake detection, local speech recognition and command routing. The Chrome extension checks each field before applying a suggested value.

The assistant offers a review step for uncertain fields. Its form workflow stops before submission so the person filling out the form keeps the final decision.

## Data flow

```mermaid
flowchart LR
    A["Microphone"] --> B["Local speech"] --> C["Intent router"] --> D["Reviewed action"]
```

[Releases](https://github.com/Kidrah-kun/kidrah/releases) · [Project guide](../../README.md)
