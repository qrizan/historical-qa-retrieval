# Lisensi Data dan Model

Lisensi di file ini hanya berlaku untuk **data turunan Wikipedia** yang dipakai aplikasi. Kode di repo ini tidak tercakup (lihat bagian Kode).

## Data

- **Sumber:** artikel Wikipedia Bahasa Indonesia ([id.wikipedia.org](https://id.wikipedia.org)) bertema sejarah Indonesia, ditulis oleh para kontributor Wikipedia. Daftar penulis setiap artikel ada di halaman riwayat artikel tersebut.
- **Lisensi:** [Creative Commons Attribution-ShareAlike 4.0 International (CC BY-SA 4.0)](https://creativecommons.org/licenses/by-sa/4.0/).
- **Perubahan:** teks artikel dipecah per paragraf dan dibersihkan untuk keperluan pencarian.
- **Atribusi di aplikasi:** setiap hasil pencarian menampilkan judul artikel dan tautan ke artikel aslinya di Wikipedia.

### Data turunan

File berikut berisi atau diturunkan dari teks Wikipedia di atas, dan dirilis di bawah **CC BY-SA 4.0**:

| File | Isi |
|---|---|
| `metadata.json` | Teks paragraf beserta judul dan ID artikel Wikipedia |
| `embeddings.npy` | Vektor embedding yang dihitung dari teks paragraf |

Kedua file ini didistribusikan lewat repo Hugging Face [qrizan/indonesian-historical-qa-artifacts](https://huggingface.co/qrizan/indonesian-historical-qa-artifacts) dan ikut di dalam image Docker aplikasi.

## Model

`model.onnx` dan `model.onnx.data` adalah hasil fine-tuning dari [LazarusNLP/all-indo-e5-small-v4](https://huggingface.co/LazarusNLP/all-indo-e5-small-v4). Model induk tidak mencantumkan lisensi di halaman Hugging Face-nya (dicek Desember 2026). Repo ini tidak mengklaim lisensi apa pun atas bobot model.

## Kode

Kode aplikasi dan infrastruktur di repo ini tidak berada di bawah CC BY-SA dan belum dirilis dengan lisensi open source.