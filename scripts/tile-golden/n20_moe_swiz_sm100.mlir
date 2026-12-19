cuda_tile.module @m {
  entry @n20_moe_swiz_sm100(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<bf16>>, %arg2: tile<ptr<i32>>, %arg3: tile<ptr<i32>>, %arg4: tile<ptr<bf16>>) {
    %0 = make_token : token
    %1 = constant <i32: 0> : tile<i32>
    %2, %3, %4 = get_tile_block_id : tile<i32>
    %5 = constant <i32: 16> : tile<i32>
    %6 = divi %2, %5 signed : tile<i32>
    %7 = constant <i32: 8> : tile<i32>
    %8 = muli %6, %7 : tile<i32>
    %9 = remi %2, %5 signed : tile<i32>
    %10 = constant <i32: 8> : tile<i32>
    %11 = remi %9, %10 signed : tile<i32>
    %12 = addi %8, %11 : tile<i32>
    %13 = divi %9, %10 signed : tile<i32>
    %14 = assume div_by<16>, %arg3 : tile<ptr<i32>>
    %15 = make_tensor_view %14, shape = [16], strides = [1] : tensor_view<16xi32, strides=[1]>
    %16 = make_partition_view %15 : partition_view<tile=(1), padding_value = zero, tensor_view<16xi32, strides=[1]>, dim_map=[0]>
    %17, %18 = load_view_tko weak %16[%12] token=%0 : partition_view<tile=(1), padding_value = zero, tensor_view<16xi32, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<1xi32>, token
    %19 = reshape %17 : tile<1xi32> -> tile<i32>
    %20 = assume div_by<16>, %arg2 : tile<ptr<i32>>
    %21 = make_tensor_view %20, shape = [2048], strides = [1] : tensor_view<2048xi32, strides=[1]>
    %22 = make_partition_view %21 : partition_view<tile=(128), padding_value = zero, tensor_view<2048xi32, strides=[1]>, dim_map=[0]>
    %23, %24 = load_view_tko weak %22[%12] token=%0 : partition_view<tile=(128), padding_value = zero, tensor_view<2048xi32, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<128xi32>, token
    %25 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
    %26 = offset %25, %1 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %27 = make_tensor_view %26, shape = [256, 256], strides = [256, 1] : tensor_view<256x256xbf16, strides=[256, 1]>
    %28 = make_gather_scatter_view %27 : gather_scatter_view<tile=(128x64), padding_value = zero, tensor_view<256x256xbf16, strides=[256, 1]>, sparse_dim=0>
    %29 = assume div_by<16>, %arg4 : tile<ptr<bf16>>
    %30 = offset %29, %1 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %31 = make_tensor_view %30, shape = [2048, 512], strides = [512, 1] : tensor_view<2048x512xbf16, strides=[512, 1]>
    %32 = make_partition_view %31 : partition_view<tile=(128x256), tensor_view<2048x512xbf16, strides=[512, 1]>, dim_map=[0, 1]>
    %33 = constant <f32: 0.0> : tile<128x256xf32>
    %34 = constant <i32: 4> : tile<i32>
    %35 = constant <i32: 1> : tile<i32>
    %36 = for %37 in (%1 to %34, step %35) : tile<i32> iter_values(%38 = %33) -> (tile<128x256xf32>) {
      %39 = constant <i32: 64> : tile<i32>
      %40 = muli %37, %39 : tile<i32>
      %41, %42 = load_view_tko weak %28[%23, %40] token=%0 : gather_scatter_view<tile=(128x64), padding_value = zero, tensor_view<256x256xbf16, strides=[256, 1]>, sparse_dim=0>, tile<128xi32>, tile<i32> -> tile<128x64xbf16>, token
      %43 = assume div_by<16>, %arg1 : tile<ptr<bf16>>
      %44 = make_tensor_view %43, shape = [8, 256, 512], strides = [131072, 512, 1] : tensor_view<8x256x512xbf16, strides=[131072, 512, 1]>
      %45 = make_partition_view %44 : partition_view<tile=(1x64x256), padding_value = zero, tensor_view<8x256x512xbf16, strides=[131072, 512, 1]>, dim_map=[0, 1, 2]>
      %46, %47 = load_view_tko weak %45[%19, %37, %13] token=%0 : partition_view<tile=(1x64x256), padding_value = zero, tensor_view<8x256x512xbf16, strides=[131072, 512, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x64x256xbf16>, token
      %48 = reshape %46 : tile<1x64x256xbf16> -> tile<64x256xbf16>
      %49 = mmaf %41, %48, %38 : tile<128x64xbf16>, tile<64x256xbf16>, tile<128x256xf32>
      continue %49 : tile<128x256xf32>
    }
    %50 = ftof %36 rounding<nearest_even> : tile<128x256xf32> -> tile<128x256xbf16>
    %51 = store_view_tko weak %50, %32[%12, %13] token=%0 : tile<128x256xbf16>, partition_view<tile=(128x256), tensor_view<2048x512xbf16, strides=[512, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    return
  }
}
