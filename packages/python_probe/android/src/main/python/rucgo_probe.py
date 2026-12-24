"""两种 Python 都跑这一份：读 Word、PPT、Excel，再写一个 Excel。"""

import io


def read(word, slides, sheet):
    import docx
    import openpyxl
    import pptx

    paragraphs = len(docx.Document(io.BytesIO(bytes(word))).paragraphs)
    pages = len(pptx.Presentation(io.BytesIO(bytes(slides))).slides)
    book = openpyxl.load_workbook(io.BytesIO(bytes(sheet)))
    rows = book.active.max_row
    book.active["F1"] = "=SUM(D2:D3)"
    out = io.BytesIO()
    book.save(out)
    return f"{paragraphs} 段、{pages} 页、{rows} 行，写出 {len(out.getvalue())} 字节"
