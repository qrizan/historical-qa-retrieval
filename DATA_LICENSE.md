# Data and Model License

This license covers only the **Wikipedia-derived data** used by the app. The code in this repository is not covered (see Code).

## Data

- **Source:** Indonesian Wikipedia articles ([id.wikipedia.org](https://id.wikipedia.org)) on Indonesian history, written by Wikipedia contributors. The authors of each article are listed in its history page.
- **License:** [Creative Commons Attribution-ShareAlike 4.0 International (CC BY-SA 4.0)](https://creativecommons.org/licenses/by-sa/4.0/).
- **Changes:** article text split into paragraphs and cleaned for search.
- **Attribution in the app:** every search result shows the article title and a link to the original article on Wikipedia.

### Derived data

These files contain or are derived from the Wikipedia text above, and are released under **CC BY-SA 4.0**:

| File | Content |
|---|---|
| `metadata.json` | Paragraph text with the Wikipedia article title and ID |
| `embeddings.npy` | Embedding vectors computed from the paragraph text |

Both files are distributed through the Hugging Face repository [qrizan/indonesian-historical-qa-artifacts](https://huggingface.co/qrizan/indonesian-historical-qa-artifacts) and are included in the app's Docker image.

## Model

`model.onnx` and `model.onnx.data` are fine-tuned from [LazarusNLP/all-indo-e5-small-v4](https://huggingface.co/LazarusNLP/all-indo-e5-small-v4). The base model lists no license on its Hugging Face page (checked December 2026). This repository claims no license for the model weights.

## Code

The app and infrastructure code in this repository is not under CC BY-SA and has not been released under an open source license.
