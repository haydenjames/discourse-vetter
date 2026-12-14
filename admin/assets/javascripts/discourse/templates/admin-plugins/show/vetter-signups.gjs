import VetterSignups from "../../../../admin/components/vetter-signups";

export default <template>
  <VetterSignups
    @initialFilter={{@controller.filter}}
    @initialUser={{@controller.user}}
  />
</template>
