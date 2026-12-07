include ../../../Makefile.omd

NAME     = check_cep
VERSION  = 0.29.1
SRC      = $(VERSION).tar.gz
DIR      = $(NAME)-$(VERSION)

.PHONY: skel

upstream:
	wget -O $(SRC) https://github.com/lausser/$(NAME)/archive/refs/tags/$(SRC)

build:
	tar ozxf $(SRC)

install:
	mkdir -p $(DESTDIR)$(OMD_ROOT)/lib/monitoring-plugins
	install -m 755 $(DIR)/src/$(NAME) $(DESTDIR)$(OMD_ROOT)/lib/monitoring-plugins/

skel:

clean:
	rm -rf $(DIR)
