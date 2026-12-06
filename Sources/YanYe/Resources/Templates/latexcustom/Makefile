# ============================================================
# Makefile — LaTeX 编译自动化
# 单文件模板：正文全部写在 main.tex 内
# ============================================================

MAIN = main
LATEXMK = latexmk
LATEXMK_FLAGS = -xelatex -interaction=nonstopmode -file-line-error

.PHONY: all night clean distclean

all: $(MAIN).pdf

night:
	$(LATEXMK) $(LATEXMK_FLAGS) -jobname=$(MAIN)-night -usepretex='\PassOptionsToClass{mocha}{elegantpaper}' $(MAIN).tex

$(MAIN).pdf: $(MAIN).tex elegantpaper.cls references.bib
	$(LATEXMK) $(LATEXMK_FLAGS) $(MAIN).tex

clean:
	$(LATEXMK) -c $(MAIN).tex
	$(LATEXMK) -c -jobname=$(MAIN)-night $(MAIN).tex
	-rm -f *.bbl *.run.xml

distclean:
	$(LATEXMK) -C $(MAIN).tex
	$(LATEXMK) -C -jobname=$(MAIN)-night $(MAIN).tex
	-rm -f *.bbl *.run.xml
