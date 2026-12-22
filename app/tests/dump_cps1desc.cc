// S10: prints the compiled-in descriptor of the CPS-1 (lib/cps1.cc) as lines; scripts/s10_check.sh compares them with the record compiled from desc.toml (descrec.py dump), so that the
// two tables cannot drift apart. Linked with the base's symbols unresolved: nothing here calls into the base.
#include <stdio.h>
#include "desc.h"
#include "pad_api.h"
extern const CoreDesc cps1_desc;
int main()
{
    const CoreDesc &d = cps1_desc;
    printf("core %.4s|%s|%s|%s|%s|%s|%u|%s|%u|%s|%s|%s\n", d.id, d.cor_name, d.title, d.short_title, d.folder, d.store, (unsigned)d.min_contract, d.service_op, (unsigned)d.service_period_ms, d.needs_program, d.program_ext, d.machine_info);
    printf("video %u|%u|%u|%d|%d|%u|%u|%u|%u|%u|%u|%u\n", (unsigned)d.video.w, (unsigned)d.video.h, d.video.scale, (int)d.video.x0, (int)d.video.y0, (unsigned)d.video.fb_base, (unsigned)d.video.fb_stride, d.video.nbuf,
           d.video.reg_latest, d.video.reg_seq, d.video.reg_fb_base, d.video.reg_fb_stride);
    printf("freeze %u|%u|%u\n", d.freeze.reg_status, d.freeze.mask, d.freeze.timeout_ms);
    for (int i = 0; i < d.nsettings; i++) {
        const Setting &s = d.settings[i];
        printf("setting %s|%d|%d|%s|%s|%s", s.key, s.nvalues, s.def, s.when == WHEN_LIVE ? "live" : "reset", s.apply ? s.apply : "-", s.group ? s.group : "-");
        if (s.bind) {
            printf("|reg %u %u %u", s.bind->reg, s.bind->shift, s.bind->mask);
            if (s.bind->bytes) for (int k = 0; k < s.nvalues; k++) printf(" b%u", s.bind->bytes[k]);
        }
        for (int k = 0; k < s.nvalues; k++) printf("|%s", s.values[k]);
        printf("\n");
    }
    for (int i = 0; i < d.ntasks; i++) printf("task %s|%s|%d|%s\n", d.tasks[i].label, d.tasks[i].op, (int)d.tasks[i].closes_menu, d.tasks[i].group ? d.tasks[i].group : "-");
    for (int i = 0; i < d.nfiletypes; i++) printf("filetype %s|%s|%s\n", d.filetypes[i].ext, d.filetypes[i].actions[0].label, d.filetypes[i].actions[0].op);
    for (int i = 0; i < d.nmedia; i++) printf("media %s|%s|%s|%s|%s\n", d.media[i].name, d.media[i].state, d.media[i].exts, d.media[i].mount, d.media[i].mounted_tasks ? d.media[i].mounted_tasks : "-");
    const PadSpec *p = d.pad;
    printf("pad %u|%u|%u\n", p->reg[0], p->reg[1], p->nbuttons);
    for (int i = 0; i < p->nbuttons; i++) printf("padbtn %s|%u\n", p->names[i], p->def_map[i]);
    for (int i = 0; i < d.ncaps; i++) printf("cap %s\n", d.caps[i]);
    return 0;
}
